import Foundation

/// Test each boundary with empty local state and synthetic paired devices.
@main enum CrossDeviceCheck {
    @MainActor static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["PERSONOS_HOME"], !root.isEmpty,
              !FileManager.default.fileExists(atPath: root) else { throw LinkFailure("Require an isolated library") }
        switch env["PERSONOS_TEST_CASE"] {
        case "library": try await StudioLibraryCheck.main()
        case "folders": try await NodeFolderCheck.main()
        case "clips": try await NodeClipCheck.main()
        case "routes":
            let settings = NodeSettings(host: "sample.local", sources: [], clips: .new)
            precondition(settings.valid)
            let legacy = NodeLinkCheck.routes(settings, StudioReply())
            precondition(legacy.allSatisfy { $0.host == "unknown" })
            let current = NodeLinkCheck.routes(settings, StudioReply(acceptsClips: true, readsLibrary: false, acceptsSessions: true))
            precondition(current.first { $0.channel == "sessions" }?.selected == false)
            precondition(current.first { $0.channel == "clips" }?.host == "allowed")
            precondition(current.first { $0.channel == "library read" }?.host == "not enabled")
            print("PASS · new, legacy and independently selected routes")
        default: throw LinkFailure("Choose a test case")
        }
    }
}
