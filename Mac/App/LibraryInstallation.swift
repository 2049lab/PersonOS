#if PERSONOS_SEPARATE_LIBRARY
import Darwin
import Foundation

/// A second desktop has its own library and preferences. Fail before AppKit, the
/// registry or a connector can open a store if its identity or paths are unsafe.
enum LibraryInstallation {
    static func prepare() {
        guard let user = getpwuid(getuid()) else { exit(78) }
        let home = URL(fileURLWithPath: String(cString: user.pointee.pw_dir), isDirectory: true)
        guard FileManager.default.homeDirectoryForCurrentUser.path == home.path else { exit(78) }
        let root = Library.support
        for directory in [root.deletingLastPathComponent(), root, Library.media, Library.kristal, Library.agentHome] {
            checkDirectory(directory, create: true)
        }
        for path in ["Attachments", "Hub", "Insights", "Kristal", "Pico", "Runtime", ".kristal/.personos",
                     "KristalRetrieval", "TiMem", "TiMem/sessions"] {
            checkDirectory(root.appendingPathComponent(path), create: false)
        }
        for file in [Library.database, Library.imported, Library.kristal.appendingPathComponent("kristal.db"),
                     root.appendingPathComponent("TiMem/sessions/reading.sqlite3")] {
            checkDatabase(file)
        }

        // Several services use these environment flags to disable live integrations.
        guard setenv("PERSONOS_HOME", root.path, 1) == 0, setenv("PERSONOS_MEDIA", Library.media.path, 1) == 0,
              unsetenv("PO_SCREEN") == 0, unsetenv("PO_KEYS") == 0, unsetenv("PERSONOS_TEST_TAILNET") == 0,
              ProcessInfo.processInfo.environment["PERSONOS_HOME"] == root.path,
              ProcessInfo.processInfo.environment["PERSONOS_MEDIA"] == Library.media.path else { exit(78) }
        if CommandLine.arguments.contains("--check-library") {
            print("Independent local library verified")
            exit(0)
        }
    }

    private static func checkDirectory(_ directory: URL, create: Bool) {
        let path = directory.path
        guard directory.resolvingSymlinksInPath().path == path else { exit(78) }
        if create, mkdir(path, 0o700) != 0, errno != EEXIST { exit(78) }
        var info = stat()
        if lstat(path, &info) != 0 {
            if !create, errno == ENOENT { return }
            exit(78)
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0,
              info.st_uid == getuid() else { exit(78) }
    }

    // A dangling link can resolve to itself. Inspect each SQLite sidecar even
    // when the main file does not exist yet.
    private static func checkDatabase(_ file: URL) {
        for suffix in ["", "-journal", "-wal", "-shm"] {
            var info = stat()
            if lstat(file.path + suffix, &info) != 0 {
                if errno == ENOENT { continue }
                exit(78)
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == getuid() else { exit(78) }
        }
    }
}
#endif
