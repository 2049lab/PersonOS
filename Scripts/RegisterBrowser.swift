import Foundation

/// The developer installer explicitly requests both registrations. The app registers
/// only the browser selected by the user. Neither may overwrite another app's host.
@main
enum RegisterBrowser {
    static func main() {
        guard CommandLine.arguments.count == 3 else { exit(64) }
        let installer = BrowserExtension(app: URL(fileURLWithPath: CommandLine.arguments[1]),
                                         applicationSupport: URL(fileURLWithPath: CommandLine.arguments[2]))
        do {
            for browser in BrowserExtension.Browser.allCases {
                _ = try installer.registration(for: browser)
            }
            for browser in BrowserExtension.Browser.allCases {
                _ = try installer.prepare(for: browser, route: .check)
            }
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}
