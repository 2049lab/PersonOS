#if PERSONOS_SEPARATE_LIBRARY
import Darwin
import Foundation

/// A second installation uses the same desktop, including its real unlock and
/// onboarding. Resolve storage before creating the app or any connector. A
/// missing identity must never fall through to the normal library.
enum LibraryInstallation {
    static func prepare() {
        let prefix = "com.personos.library."
        guard let bundle = Bundle.main.bundleIdentifier, bundle.hasPrefix(prefix),
              let id = UUID(uuidString: String(bundle.dropFirst(prefix.count))),
              bundle == prefix + id.uuidString.lowercased(),
              let user = getpwuid(getuid()) else { exit(78) }
        let home = URL(fileURLWithPath: String(cString: user.pointee.pw_dir), isDirectory: true)
        let parent = home.appendingPathComponent("Library/Application Support/PersonOS Libraries")
        let root = parent.appendingPathComponent(id.uuidString.lowercased())
        let photos = root.appendingPathComponent("Media")
        let archive = root.appendingPathComponent(".kristal")
        let files = FileManager.default
        guard files.homeDirectoryForCurrentUser.path == home.path else { exit(78) }
        for dir in [parent, root, photos, archive] {
            var info = stat()
            guard dir.resolvingSymlinksInPath().path == dir.path,
                  mkdir(dir.path, 0o700) == 0 || errno == EEXIST,
                  lstat(dir.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_mode & 0o077 == 0, info.st_uid == getuid() else { exit(78) }
        }
        guard setenv("PERSONOS_HOME", root.path, 1) == 0, setenv("PERSONOS_MEDIA", photos.path, 1) == 0,
              unsetenv("PO_SCREEN") == 0, unsetenv("PO_KEYS") == 0,
              Library.support.path == root.path, Library.media.path == photos.path,
              Library.kristal.path == archive.path, Library.agentHome.path == home.path,
              !SessionPolicy.independentWorker else { exit(78) }
        for file in [Library.database, Library.imported, archive.appendingPathComponent("kristal.db"),
                     root.appendingPathComponent("TiMem/sessions/reading.sqlite3")] {
            guard file.resolvingSymlinksInPath().path == file.path else { exit(78) }
        }
        do { try Library.requireWelcomeLibrary() } catch { exit(78) }
        if CommandLine.arguments.contains("--check-library") {
            print("Independent local library verified")
            exit(0)
        }
    }
}
#endif
