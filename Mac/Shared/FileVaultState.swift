import Foundation

/// An optional diagnostic for privacy settings and the inbox doctor.
enum FileVaultState: Equatable {
    case enabled, disabled, unknown

    static func parse(exit: Int32, output: String) -> Self {
        switch (exit, output.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case (0, "true"): return .enabled
        case (1, "false"): return .disabled
        default: return .unknown
        }
    }

    static func read() -> Self {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/fdesetup")
        process.arguments = ["isactive"]
        process.environment = ["LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return .unknown }
        guard finished.wait(timeout: .now() + 5) == .success else {
            if process.isRunning { process.terminate() }
            return .unknown
        }
        guard process.terminationReason == .exit,
            let data = try? pipe.fileHandleForReading.readToEnd(),
            let output = String(data: data, encoding: .utf8)
        else { return .unknown }
        return parse(exit: process.terminationStatus, output: output)
    }
}
