import Darwin
import Foundation

enum TerminalKey: Equatable {
    case up, down, left, right, tab, backtab, enter, escape, backspace
    case paste(String), character(Character), quit, resize, interrupted, tick
}

/// One foreground dashboard owns the terminal. kqueue delivers signals alongside
/// keystrokes, so all rendering and restoration happen on the calling thread.
final class Terminal {
    static var interactive: Bool {
        isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1 &&
            ProcessInfo.processInfo.environment["TERM"] != "dumb"
    }

    var size: (columns: Int, rows: Int) {
        var window = winsize()
        guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &window) == 0, window.ws_col > 0, window.ws_row > 0
        else { return (80, 24) }
        return (Int(window.ws_col), Int(window.ws_row))
    }

    private var queue: Int32 = -1
    private var saved: termios?
    private var handlers: [(Int32, sigaction)] = []
    private var previous = [String]()
    private var dimensions = (0, 0)
    private var input = [UInt8]()
    private var escapeUntil = 0
    private static let pasteBegin = Array("\u{1b}[200~".utf8)
    private static let pasteEnd = Array("\u{1b}[201~".utf8)
    private var pasting = false
    private var pastedBytes = [UInt8]()
    private var disconnected = false
    private static var now: Int { Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) }
    private static var failure: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    deinit { close() }

    func open() throws {
        guard queue < 0 else { return }
        guard Self.interactive else { throw POSIXError(.ENOTTY) }
        var attributes = termios()
        guard tcgetattr(STDIN_FILENO, &attributes) == 0 else { throw Self.failure }
        queue = kqueue()
        guard queue >= 0 else { throw Self.failure }
        do {
            guard fcntl(queue, F_SETFD, FD_CLOEXEC) == 0 else { throw Self.failure }
            try watch(STDIN_FILENO, EVFILT_READ)
            // A caught disposition reverts to the default in child executables.
            // The empty handler does no work in signal context.
            for number in [SIGWINCH, SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGTSTP] {
                try watch(number, EVFILT_SIGNAL)
                var action = sigaction(), old = sigaction()
                action.__sigaction_u.__sa_handler = { _ in }
                guard sigaction(number, &action, &old) == 0 else { throw Self.failure }
                handlers.append((number, old))
            }
            var raw = attributes
            cfmakeraw(&raw)
            guard tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0 else { throw Self.failure }
            saved = attributes
            disconnected = false
            guard send("\u{1b}[?1049h\u{1b}[?25l\u{1b}[?2004h") else { throw Self.failure }
        } catch {
            close()
            throw error
        }
    }

    private func watch(_ ident: Int32, _ filter: Int32) throws {
        var change = kevent(ident: UInt(ident), filter: Int16(filter), flags: UInt16(EV_ADD),
                            fflags: 0, data: 0, udata: nil)
        guard kevent(queue, &change, 1, nil, 0, nil) != -1 else { throw Self.failure }
    }

    func close() {
        guard queue >= 0 else { return }
        if var attributes = saved {
            _ = send("\u{1b}[?2004l\u{1b}[0m\u{1b}[?1049l\u{1b}[?25h")
            while tcsetattr(STDIN_FILENO, TCSANOW, &attributes) == -1 && errno == EINTR {}
            saved = nil
        }
        for (number, var old) in handlers.reversed() { sigaction(number, &old, nil) }
        handlers.removeAll()
        Darwin.close(queue)
        queue = -1
        previous.removeAll()
        dimensions = (0, 0)
        input.removeAll()
        pasting = false
        pastedBytes.removeAll()
        escapeUntil = 0
    }

    /// The caller supplies sanitized, width-bounded rows. A single write carries
    /// the changed rows and clears any surplus rows from the previous frame.
    func draw(_ lines: [String]) {
        guard saved != nil, !disconnected else { return }
        let current = size
        var output = ""
        if current != dimensions {
            dimensions = current
            previous.removeAll()
            output = "\u{1b}[2J"
        }
        let frame = Array(lines.prefix(current.rows))
        for row in 0..<max(previous.count, frame.count) {
            let text = row < frame.count ? frame[row] : ""
            if row < previous.count && previous[row] == text { continue }
            output += "\u{1b}[\(row + 1);1H\u{1b}[2K" + text + "\u{1b}[0m"
        }
        if !output.isEmpty { disconnected = !send(output) }
        previous = frame
    }

    private func send(_ string: String) -> Bool {
        var text = string
        return text.withUTF8 { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(STDOUT_FILENO, bytes.baseAddress! + offset, bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
    }

    func read(timeoutMS: Int) -> TerminalKey {
        guard saved != nil, !disconnected else { return .quit }
        let deadline = Self.now + min(86_400_000, max(0, timeoutMS))
        while true {
            if let key = nextKey() { return key }
            let stop = escapeUntil > 0 ? min(deadline, escapeUntil) : deadline
            let delay = max(0, stop - Self.now)
            var timeout = timespec(tv_sec: delay / 1000, tv_nsec: delay % 1000 * 1_000_000)
            var event = kevent()
            let n = kevent(queue, nil, 0, &event, 1, &timeout)
            if n < 0 && errno == EINTR { continue }
            if n == 0 { return nextKey() ?? .tick }
            guard n > 0 else { return .interrupted }
            if event.filter == EVFILT_SIGNAL {
                if event.ident == SIGWINCH { dimensions = (0, 0); return .resize }
                return .interrupted
            }
            var bytes = [UInt8](repeating: 0, count: 256)
            let count = Darwin.read(STDIN_FILENO, &bytes, bytes.count)
            if count == -1 && (errno == EINTR || errno == EAGAIN) { continue }
            guard count > 0 else { return .quit }
            input.append(contentsOf: bytes.prefix(count))
            if !pasting && input.first == 27 { escapeUntil = Self.now + 60 }
            if Self.now >= deadline { return nextKey() ?? .tick }
        }
    }

    private func nextKey() -> TerminalKey? {
        while let first = input.first {
            // Pasted text must never run commands, including a trailing Return.
            if pasting {
                // Ctrl-C must still work if the paste terminator never arrives.
                if first == 3 { input.removeFirst(); return .interrupted }
                let end = Self.pasteEnd
                if input.starts(with: end) {
                    input.removeFirst(end.count)
                    pasting = false
                    defer { pastedBytes.removeAll(keepingCapacity: true) }
                    if pastedBytes.count <= 1024, let text = String(bytes: pastedBytes, encoding: .utf8) {
                        return .paste(text)
                    }
                    continue
                }
                if first == 27 && end.starts(with: input) { return nil }
                if pastedBytes.count <= 1024 { pastedBytes.append(first) }
                input.removeFirst()
                continue
            }
            if first == 27 { return escapeKey() }
            if first >= 128 {
                guard (0xC2...0xF4).contains(first) else { input.removeFirst(); continue }
                let length = first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4
                let prefix = input.prefix(length)
                guard prefix.dropFirst().allSatisfy({ $0 & 0xC0 == 0x80 })
                else { input.removeFirst(); continue }
                guard prefix.count == length else { return nil }
                let character = String(bytes: prefix, encoding: .utf8)?.first
                input.removeFirst(length)
                if let character { return .character(character) }
                continue
            }
            input.removeFirst()
            switch first {
            case 3, 26, 28: return .interrupted
            case 4: return .quit
            case 8, 127: return .backspace
            case 9: return .tab
            case 10, 13: return .enter
            case 32...126: return .character(Character(UnicodeScalar(first)))
            default: continue
            }
        }
        return nil
    }

    /// Keep an incomplete CSI, SS3 or UTF-8 prefix across polling intervals.
    private func escapeKey() -> TerminalKey? {
        if escapeUntil == 0 { escapeUntil = Self.now + 60 }
        if input.count > 1 && input[1] != 91 && input[1] != 79 {
            input.removeFirst()
            escapeUntil = 0
            return .escape
        }
        if let end = input.dropFirst(2).firstIndex(where: { !(0x20...0x3f).contains($0) }) {
            // A control key can interrupt a truncated sequence. Preserve it for the next read.
            guard (0x40...0x7e).contains(input[end]) else {
                input.removeFirst(end)
                escapeUntil = 0
                return .tick
            }
            defer { input.removeFirst(end + 1); escapeUntil = 0 }
            if input.starts(with: Self.pasteBegin) { pasting = true }
            switch input[end] {
            case 65: return .up
            case 66: return .down
            case 67: return .right
            case 68: return .left
            case 90: return .backtab
            default: return .tick
            }
        }
        guard Self.now >= escapeUntil || input.count > 64 else { return nil }
        escapeUntil = 0
        input.removeAll()
        return .escape
    }
}
