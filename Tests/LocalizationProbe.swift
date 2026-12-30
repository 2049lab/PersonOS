import Foundation

// A failed check should exit like a command-line test, without crashing a GUI process.
enum LocalizationProbe {
    static func fail(_ message: String, file: StaticString = #fileID, line: UInt = #line) -> Never {
        let error = "PersonOSLanguageCheck \(file):\(line) · \(message)\n"
        FileHandle.standardError.write(Data(error.utf8))
        exit(1)
    }

    static func require(_ condition: Bool, _ message: String,
                        file: StaticString = #fileID, line: UInt = #line) {
        if !condition { fail(message, file: file, line: line) }
    }

    static func verify(_ label: String, english: Bool, file: StaticString = #fileID, line: UInt = #line) {
        // Script extensions include shared punctuation such as U+00B7.
        // Use the catalog scanner's ideograph range, including CJK Extension A.
        let han = label.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
        require(!label.isEmpty && english != han, "Unexpected label for \(english ? "en" : "zh"): \(label)",
                file: file, line: line)
    }

    static func language() -> String {
        require(Bundle.main.bundleIdentifier == "org.example.PersonOSLanguageCheck", "Unexpected test bundle")
        require(ProcessInfo.processInfo.processName == "PersonOSLanguageCheck", "Unexpected executable")
        guard let requested = CommandLine.arguments.dropFirst().first, ["zh", "en", "--negative"].contains(requested)
        else { fail("Expected zh or en") }
        verify("PersonOS · Analysis Model", english: true)
        verify("PersonOS · 分析模型", english: false)
        if requested == "--negative" { verify("未翻译的测试标签", english: true) }
        return requested
    }
}
