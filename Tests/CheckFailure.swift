import Foundation

/// Failed test expectations should fail the harness without invoking macOS Crash Reporter.
func failCheck(_ message: String, file: String = #fileID, line: Int = #line) -> Never {
    FileHandle.standardError.write(Data("FAIL \(file) line \(line) — \(message)\n".utf8))
    exit(EXIT_FAILURE)
}

func requireCheck(_ passed: Bool, file: String = #fileID, line: Int = #line) {
    if !passed { failCheck("Expectation failed", file: file, line: line) }
}
