import AppKit
import Darwin
import Foundation

/// Native messaging launches a helper executable, not the desktop process.
struct BrowserRoute {
    let app: URL
    let identity: BrowserIdentity

    static func launch() throws -> Self {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = UInt32(path.count)
        guard proc_pidpath(getpid(), &path, length) > 0 else { throw BrowserIdentity.Error.invalid }
        let executable = URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
        let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let identity = try BrowserIdentity(app: app, separate: Library.separateInstall)
        guard CommandLine.arguments.dropFirst().first == identity.origin else { throw BrowserIdentity.Error.invalid }
        if Library.separateInstall {
            guard executable.path == app.appendingPathComponent("Contents/Helpers/PersonOSBridge").path,
                  identity.version(in: app.appendingPathComponent("Contents/Resources/Browser")) != nil,
                  let user = getpwuid(getuid()) else { throw BrowserIdentity.Error.invalid }
            let home = URL(fileURLWithPath: String(cString: user.pointee.pw_dir), isDirectory: true)
            guard home.path == FileManager.default.homeDirectoryForCurrentUser.path else {
                throw BrowserIdentity.Error.invalid
            }
            try activate(identity, home: home)
        }
        return Self(app: app, identity: identity)
    }

    static func activate(_ identity: BrowserIdentity, home: URL) throws {
        let root = try identity.root(home: home)
        let media = root.appendingPathComponent("Media")
        guard setenv("PERSONOS_HOME", root.path, 1) == 0, setenv("PERSONOS_MEDIA", media.path, 1) == 0,
              Library.support.path == root.path, Library.media.path == media.path,
              Library.kristal.path == root.appendingPathComponent(".kristal").path else {
            throw BrowserIdentity.Error.invalid
        }
    }

    /// Attribute the ping to the browser process that launched the helper.
    /// A browser name in page text or in a request cannot select its receipt.
    func acknowledge(version: String, enabled: Bool) {
        guard version.utf8.count <= 32,
              version.isEmpty || version.range(of: #"^[0-9]+(?:\.[0-9]+){0,3}$"#, options: .regularExpression) != nil,
              let parent = NSRunningApplication(processIdentifier: getppid()),
              let browser = ClipBrowser.allCases.first(where: { $0.bundle == parent.bundleIdentifier })
        else { return }
        let ping = BrowserHandshake(browser: browser, pid: parent.processIdentifier, origin: identity.origin,
                                    version: version, enabled: enabled, time: Date())
        try? ping.save(under: Library.support)
    }

    func open(_ url: URL) -> Bool {
        guard identity.library != nil else { return NSWorkspace.shared.open(url) }
        // Do not resolve personos:// through the default app on a shared Mac.
        var opened: Bool?
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { result, _ in
            DispatchQueue.main.async { opened = result?.bundleURL?.standardizedFileURL.path == self.app.path }
        }
        let deadline = Date().addingTimeInterval(8)
        while opened == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return opened == true
    }
}
