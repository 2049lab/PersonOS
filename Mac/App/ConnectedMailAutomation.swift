import AppKit
import Darwin

enum ConnectedMailAutomation {
    struct NotRunning: Error {}

    // Account IDs and mailbox names go through stdin, never the process list.
    static func run(_ script: String, background: Bool) async throws -> Data {
        if background {
            guard let mail = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail")
                .first(where: { !$0.isTerminated && $0.isFinishedLaunching }) else { throw NotRunning() }
            let target = NSAppleEventDescriptor(processIdentifier: mail.processIdentifier)
            let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
            if status == procNotFound { throw NotRunning() }
            guard status == noErr else { throw ConnectedMail.permission }
        }
        let task = Process(), input = Pipe(), output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-l", "JavaScript", "-"]
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        let fd = output.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw ConnectedMail.unavailable }
        try Task.checkCancellation()
        try task.run()
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            if task.isRunning { task.terminate() }
        }
        try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
        try input.fileHandleForWriting.close()
        let deadline = ContinuousClock.now.advanced(by: .seconds(background ? 40 : 75))
        var data = Data(), bytes = [UInt8](repeating: 0, count: 32768)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw ConnectedMail.timeout }
            let n = Darwin.read(fd, &bytes, bytes.count)
            if n > 0 {
                guard data.count + n <= 4 * 1024 * 1024 else { throw ConnectedMail.unavailable }
                data.append(bytes, count: n)
            } else if n == 0 && !task.isRunning {
                guard task.terminationStatus == 0 else { throw ConnectedMail.unavailable }
                return data
            } else if n == 0 || errno == EAGAIN || errno == EINTR {
                try await Task.sleep(for: .milliseconds(20))
            } else { throw ConnectedMail.unavailable }
        }
    }

    static let script = #"""
    function mailRequest(request) {
        function changed() { throw {errorNumber: -1728}; }
        function unique(items) {
            if (items.length !== 1) changed();
            return items[0];
        }
        function list(accounts) {
            const choices = [];
            function visit(parent, account, group, path) {
                for (const box of parent.mailboxes()) {
                    if (path.length === 24 || choices.length === 4096) changed();
                    const next = path.concat(box.name());
                    choices.push({scope: {account, path: next}, group});
                    visit(box, account, group, next);
                }
            }
            const accountNames = accounts.map(a => a.name());
            for (const account of accounts) {
                const id = account.id(), name = account.name();
                let group = name;
                if (accountNames.filter(n => n === name).length > 1) {
                    const addresses = account.emailAddresses();
                    group += " · " + (addresses[0] || id.slice(-6));
                }
                visit(account, id, group, []);
                if (account.id() !== id) changed();
            }
            return {choices, noAccount: accounts.length === 0};
        }
        // Compare the boundary with the actual top-level folder found through
        // account.mailboxes(). Mail can report its container as missing.
        function rootParent(box) {
            try {
                const parent = box.container();
                return parent == null ? null : parent.name();
            } catch (error) {
                if (error.errorNumber === -1728) return null;
                throw error;
            }
        }
        function resolve(accounts, scope) {
            const account = unique(accounts.filter(a => a.id() === scope.account));
            const root = unique(account.mailboxes().filter(b => b.name() === scope.path[0]));
            const boundary = rootParent(root);
            let box = root;
            for (const name of scope.path.slice(1)) {
                box = unique(box.mailboxes().filter(b => b.name() === name));
            }
            if (box.account().id() !== scope.account) changed();
            return {box, boundary, scope};
        }
        function verify(box, {scope, boundary}) {
            if (box.account().id() !== scope.account) changed();
            for (let i = scope.path.length - 1; i >= 0; --i) {
                if (box.name() !== scope.path[i]) changed();
                if (i) box = box.container();
            }
            if (rootParent(box) !== boundary) changed();
        }
        function compare(a, b) {
            return a.time - b.time || a.slot - b.slot || a.local - b.local;
        }
        function positions(box, slot) {
            // Filter in Mail. Never fetch every message or ask for the properties bag.
            const range = box.messages.whose({_and: [
                {dateReceived: {_greaterThan: new Date((request.start - 1) * 1000)}},
                {dateReceived: {_lessThan: new Date((request.end + 1) * 1000)}}
            ]});
            function position(local, date, verified) {
                const time = Math.floor(date.getTime() / 1000);
                if (!Number.isSafeInteger(local) || local <= 0 || local !== verified ||
                    !Number.isFinite(time) || time < request.start || time > request.end) changed();
                return {time, slot, local};
            }
            // Single matches can arrive as scalar Apple event descriptors.
            const column = value => Array.isArray(value) ? value : [value];
            let ids, dates, verifyIds;
            try {
                ids = column(range.id());
                if (!ids.length) return [];
                dates = column(range.dateReceived());
                verifyIds = column(range.id());
            } catch (error) {
                // If projection is unsupported, enumerate only the same filtered
                // specifier. Never retry a permissions error or scan the whole box.
                const unsupported = error.errorNumber == null ? error instanceof TypeError
                    : [-1700, -1708, -1728].includes(error.errorNumber);
                if (typeof range !== "function" || !unsupported) throw error;
                return column(range()).map(m => position(m.id(), m.dateReceived(), m.id()));
            }
            if (ids.length !== dates.length || ids.length !== verifyIds.length) changed();
            return ids.map((id, i) => position(id, dates[i], verifyIds[i]));
        }
        function header(boxes, position) {
            const selected = boxes[position.slot];
            const message = selected.box.messages.byId(position.local);
            verify(message.mailbox(), selected);
            if (message.id() !== position.local ||
                Math.floor(message.dateReceived().getTime() / 1000) !== position.time) changed();
            if (message.deletedStatus() || message.junkMailStatus()) return null;
            const row = {position, messageID: message.messageId(), subject: (message.subject() || "").slice(0, 512)};
            if (request.sender) row.sender = (message.sender() || "").slice(0, 512);
            if (message.id() !== position.local) changed();
            verify(message.mailbox(), selected);
            return row;
        }
        function read(accounts) {
            const deadline = Date.now() + 18000;
            const boxes = request.boxes.map(scope => resolve(accounts, scope));
            const matches = [];
            boxes.forEach(({box}, slot) => {
                for (const row of positions(box, slot)) matches.push(row);
            });
            matches.sort(compare);
            let page;
            if (request.preview) page = matches.reverse();
            else if (request.after) page = matches.filter(x => compare(x, request.after) > 0);
            else {
                // Recheck a bounded tail for late delivery. Prioritize forward progress.
                const first = matches.findIndex(x => x.time > request.through);
                const split = first < 0 ? matches.length : first;
                page = matches.slice(Math.max(0, split - 64));
            }
            const headers = [];
            let after = null, examined = 0;
            const limit = request.preview ? 3 : 200;
            for (const position of page) {
                const row = header(boxes, position);
                ++examined;
                if (row) headers.push(row);
                // A mailbox with many skipped items must still make progress.
                // Leave time for validation and the host's checkpoint transaction.
                if (headers.length === limit || (!request.preview && (examined >= 400 || Date.now() > deadline))) {
                    if (!request.preview && position !== page[page.length - 1]) after = position;
                    break;
                }
            }
            boxes.forEach(selected => verify(selected.box, selected));
            return {headers, after};
        }
        try {
            const app = Application("com.apple.mail");
            if (request.background && !app.running()) return JSON.stringify({error: -600});
            const accounts = app.accounts().filter(a => a.enabled());
            return JSON.stringify(request.boxes.length ? read(accounts) : list(accounts));
        } catch (error) {
            return JSON.stringify({error: Number(error.errorNumber) || -1});
        }
    }
    """#
}
