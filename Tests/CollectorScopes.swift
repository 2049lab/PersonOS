import Foundation

enum CollectorScopes {
    static func check(_ entries: [HubEntry]) throws {
        let official = entries.filter { $0.source.isDefault && !$0.isLocal }
        let groups: [(SnapshotScope, Set<String>)] = [
            (.standard, ["git-activity"]),
            (.local, ["apple-notes", "things"]),
            (.directory, ["obsidian", "trae", "cursor", "copilot", "zotero-local", "logseq", "calibre"])
        ]
        for (scope, ids) in groups {
            let matches = official.filter { ids.contains($0.package.id) }
            try LocalSmoke.check(matches.count == ids.count, "Missing collectors for the \(scope) scope")
            for entry in matches {
                let name = entry.package.id
                try LocalSmoke.check(entry.snapshotProfile && entry.scope == scope,
                                     "Incorrect snapshot authorization for " + name)
                try LocalSmoke.check(entry.snapshotUsesDirectory == (scope == .directory),
                                     "Incorrect directory picker for " + name)
                try LocalSmoke.check(!entry.supportsGitLabInstance,
                                     "GitLab server field exposed to " + name)
            }
        }
        try LocalSmoke.check(official.allSatisfy { $0.disclosure != nil && !$0.collectionCadence.isEmpty },
                             "Every official collector needs a preview")
        guard let source = official.first?.source else { throw LocalFailure("Missing default Hub") }
        for (slug, scope) in [("joplin", SnapshotScope.account), ("feishu", .session)] {
            let entry = try legacy(slug, source: source)
            try LocalSmoke.check(entry.scope == scope && entry.managementOnly && !entry.isOfficial,
                                 "Legacy account changed scope: " + slug)
        }
        try checkMailOptions(legacy("gmail", source: source))
        try checkServers()
        try checkDirectory()
    }

    /// Model a receipt left behind by a previous catalog. Never register or run these workers.
    static func legacy(_ slug: String, source: HubSource) throws -> HubEntry {
        let root = URL(fileURLWithPath: "Hub/connectors").appendingPathComponent(slug)
        let decoder = JSONDecoder()
        let package = try decoder.decode(HubPackage.self, from: Data(contentsOf: root.appendingPathComponent("connector.json")))
        let disclosure = try decoder.decode(HubDisclosure.self, from: Data(contentsOf: root.appendingPathComponent("disclosure.json")))
        return HubEntry(id: source.id + "/" + slug, package: package, source: source,
                        installed: true, bundled: false, canInstall: false, updateAvailable: false,
                        reason: "", digest: "fixture", isLocal: false, installedDigest: "fixture",
                        installedVersion: package.version, installedExtensions: nil, active: false, status: "",
                        disclosure: disclosure, publisherUnknown: false, unlisted: source.isDefault)
    }

    static func checkMailOptions(_ entry: HubEntry) throws {
        let concise = entry.selectedDisclosure(["mail"], includeSender: false)
        try LocalSmoke.check(concise?.saves.contains("发件人") == false && concise?.example.contains("林晓") == false
                             && entry.mailOptions(selected: true, includeSender: false)["mailFields"] == "subject"
                             && entry.mailOptions(selected: false, includeSender: false).isEmpty,
                             "Subject-only and non-mail selections must stay separate")
        if entry.package.id == "gmail" {
            let complete = entry.selectedDisclosure(["mail"])
            try LocalSmoke.check(concise?.saves.contains("原邮件链接") == true &&
                                 complete?.saves.contains("原邮件链接") == true && complete?.saves.contains("发件人") == true,
                                 "Gmail links must not depend on sharing the sender")
        } else {
            let mail = entry.selectedDisclosure(["mail"])
            let notes = entry.selectedDisclosure(["notes"])
            try LocalSmoke.check(mail?.reads.contains("7 天") == true && mail?.saves.contains("发件人") == true
                                 && mail?.saves.contains("正文") == false && notes?.saves.contains("邮件") == false,
                                 "Preview must follow the selected feeds")
        }
    }

    private static func reject(_ reason: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch { return }
        try LocalSmoke.check(false, reason)
    }

    private static func checkServers() throws {
        for (raw, expected) in [
            ("", "https://gitlab.com"),
            ("https://Git.Example.org", "https://git.example.org"),
            ("https://Git.Example.org:8443/platform/Team", "https://git.example.org:8443/platform/Team")
        ] {
            let actual = try GitLabServer.normalized(raw)
            try LocalSmoke.check(actual == expected, "GitLab instance normalization changed the server or base path")
            try LocalSmoke.check(try GitLabServer.normalized(actual) == actual,
                                 "A saved GitLab server changed on reconnection")
        }
        for address in [
            "http://git.example.org", "https://name:pass@git.example.org", "https://name@git.example.org",
            "https://git.example.org/Team?token=fixture", "https://git.example.org/Team#page",
            "https://git.example.org/a/../b", "https://git.example.org/api/v4",
            "https://git.example.org/Team/api/v4"
        ] {
            try reject("An unsafe or API-specific GitLab address was accepted: " + address) {
                _ = try GitLabServer.normalized(address)
            }
        }
    }

    private static func checkDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Notes Library")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for slug in ["obsidian", "logseq", "calibre", "zotero-local"] {
            try LocalSmoke.check(!HubDirectory.recognizes(folder, as: slug), "Accepted an unrelated folder for " + slug)
        }
        let marker = folder.appendingPathComponent(".obsidian")
        try fm.createSymbolicLink(at: marker, withDestinationURL: root)
        try LocalSmoke.check(!HubDirectory.recognizes(folder, as: "obsidian"), "Followed a linked library marker")
        try fm.removeItem(at: marker)
        for subdirectory in [".obsidian", "logseq", "pages"] {
            try fm.createDirectory(at: folder.appendingPathComponent(subdirectory), withIntermediateDirectories: false)
        }
        for name in ["metadata.db", "zotero.sqlite"] {
            try Data("library".utf8).write(to: folder.appendingPathComponent(name))
        }
        for slug in ["obsidian", "logseq", "calibre", "zotero-local"] {
            try LocalSmoke.check(HubDirectory.recognizes(folder, as: slug), "Missed library for " + slug)
        }
        let grant = try HubDirectory.fingerprint(folder.path)
        let request = ["id": "obsidian", "input": folder.path, "output": root.path, "directoryGrant": grant]
        var job = request
        try HubDirectory.verify(&job)
        try LocalSmoke.check(!grant.isEmpty && job == request.filter { $0.key != "directoryGrant" },
                             "Directory verification must consume only the private grant")
        for path in ["/", fm.homeDirectoryForCurrentUser.path, "Notes Library"] {
            try reject("Directory authorization accepted a root or relative path") {
                _ = try HubDirectory.fingerprint(path)
            }
        }
        var altered = request
        altered["directoryGrant"] = "wrong-fingerprint"
        try reject("An unrelated fingerprint authorized access") { try HubDirectory.verify(&altered) }

        let original = root.appendingPathComponent("Original")
        try fm.moveItem(at: folder, to: original)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        var replaced = request
        try reject("An existing grant followed a replacement directory") { try HubDirectory.verify(&replaced) }
        try fm.removeItem(at: folder)
        try fm.createSymbolicLink(at: folder, withDestinationURL: original)
        var linked = request
        try reject("An existing grant followed a symlink back to the original directory") {
            try HubDirectory.verify(&linked)
        }
        try reject("A symlink received a new directory grant") {
            _ = try HubDirectory.fingerprint(folder.path)
        }
    }
}

extension CollectorScopes {
    @MainActor static func checkVault(_ hub: HubStore, fixtures: URL, scratch: URL) async throws {
        let fm = FileManager.default
        let vault = scratch.appendingPathComponent("Garden")
        try fm.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let note = vault.appendingPathComponent("Things.md")
        try Data("Prepare [[Garden]]".utf8).write(to: note)
        let urls = try fm.contentsOfDirectory(at: fixtures, includingPropertiesForKeys: nil)
        guard let zip = urls.first(where: { $0.lastPathComponent.hasPrefix("obsidian-") }),
              let preview = await hub.local(zip), preview.snapshotUsesDirectory, preview.canInstall,
              !preview.needsExport else { throw LocalFailure("Unable to preview a vault collector " + hub.issue) }
        await hub.install(preview)
        guard let item = hub.entries.first(where: { $0.id == preview.id && $0.installed && !$0.active })
        else { throw LocalFailure("Unable to install the vault package " + hub.issue) }
        let path = vault.resolvingSymlinksInPath().path
        var selection = item.validatedInput(vault.resolvingSymlinksInPath())
        try LocalSmoke.check(selection.input?.path == path && selection.issue.isEmpty, "Valid vault was rejected")
        selection = item.validatedInput(fm.temporaryDirectory.resolvingSymlinksInPath())
        try LocalSmoke.check(selection.input == nil && !selection.issue.isEmpty,
                             "Selecting a prohibited root must clear the previously accepted vault")
        let fields = ["input": path, "account": "local", "directoryGrant": try HubDirectory.fingerprint(path)]
        await hub.connectSnapshot(item, options: fields, credentials: [:])
        for _ in 0..<180 {
            if hub.entries.first(where: { $0.id == item.id })?.status.contains("新增或更新 1 条") == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let grant = HubSnapshot.grant(item) else { throw LocalFailure("Missing vault grant " + hub.issue) }
        let replay = try await grant.scan(item)
        try LocalSmoke.check(replay.checked == 1 && replay.writes == 0, "Vault scheduled run or replay failed")
        try Data("Prepare [[Garden]] and herbs".utf8).write(to: note)
        let edit = try await grant.scan(item)
        try LocalSmoke.check(edit.checked == 1 && edit.writes == 1, "Vault edit failed")
        await hub.disconnect(item)
        do {
            _ = try await grant.scan(item)
            throw LocalFailure("A disconnected vault could still run")
        } catch is CancellationError {}
        await hub.remove(item)
        print("PASS  vault ZIP consent, scheduled collection, edit, replay and revocation")
    }
}

extension CollectorScopes {
    @MainActor static func checkHook(_ hub: HubStore, fixtures: URL) async throws {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let sandbox = fixtures.deletingLastPathComponent()
        guard home.resolvingSymlinksInPath() == sandbox.appendingPathComponent("home", isDirectory: true).resolvingSymlinksInPath(),
              sandbox.lastPathComponent.hasPrefix("smoke."),
              !fm.fileExists(atPath: home.appendingPathComponent(".cursor").path) else {
            throw LocalFailure("Hook test needs a disposable Mac home")
        }
        let queue = home.appendingPathComponent("Library/Application Support/PersonOS Agent Events/cursor")
        let urls = try fm.contentsOfDirectory(at: fixtures, includingPropertiesForKeys: nil)
        guard let zip = urls.first(where: { $0.lastPathComponent.hasPrefix("cursor-") }),
              let preview = await hub.local(zip), preview.supportsAgentHook else {
            throw LocalFailure("Unable to preview editor event registration " + hub.issue)
        }
        await hub.install(preview)
        guard let item = hub.entries.first(where: { $0.id == preview.id && $0.installed && !$0.active }) else {
            throw LocalFailure("Unable to install editor event package " + hub.issue)
        }
        let receiver = home.appendingPathComponent(".cursor/personos-hook-v1/receive.py")
        try LocalSmoke.check(!fm.fileExists(atPath: receiver.path), "Installation must not activate editor events")
        try await HubChecks.withFilesPaused {
            await hub.connectHook(item)
            try LocalSmoke.check(hub.issue.contains("设置 → 访问权限") && !hub.busy && HubSnapshot.grant(item) == nil &&
                                 !fm.fileExists(atPath: receiver.path) && !fm.fileExists(atPath: queue.path),
                                 "Paused file access must prevent creation of the event queue and receiver")
        }
        await hub.connectHook(item)
        guard fm.fileExists(atPath: receiver.path), let grant = HubSnapshot.grant(item) else {
            throw LocalFailure("No editor receiver after opt-in " + hub.issue)
        }
        for _ in 0..<180 {
            if hub.entries.first(where: { $0.id == item.id })?.status.contains("已检查") == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        // Match the installer's physical path. The receiver rejects symlink components,
        // including the macOS /tmp and /var aliases used by temporary checkouts.
        guard let executable = realpath(receiver.path, nil) else { throw LocalFailure("Missing editor receiver") }
        defer { free(executable) }
        let script = String(cString: executable)
        try LocalSmoke.check(script == receiver.path || script == "/private" + receiver.path,
                             "Unexpected link in editor receiver path")
        for (event, field, value) in [("beforeSubmitPrompt", "prompt", "Garden plan"),
                                       ("afterAgentResponse", "text", "Plant mint")] {
            let process = Process(), pipe = Pipe()
            process.executableURL = WorkerRuntime.python(for: HubStore.script)
            process.arguments = ["-ISB", script]
            process.environment = ["HOME": home.path, "LANG": "en_US.UTF-8"]
            process.standardInput = pipe
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            let payload = ["hook_event_name":event, "conversation_id":"fixture", "generation_id":"first", field:value]
            try pipe.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(payload))
            try pipe.fileHandleForWriting.close()
            for _ in 0..<100 where process.isRunning { try await Task.sleep(for: .milliseconds(50)) }
            guard !process.isRunning else { process.terminate(); throw LocalFailure("Editor receiver timeout") }
            try LocalSmoke.check(process.terminationStatus == 0, "Editor receiver failed")
        }
        let first = try await grant.scan(item)
        let second = try await grant.scan(item)
        try LocalSmoke.check(first.writes == 1 && second.checked == 1 && second.writes == 0, "Event pair or replay failed")
        try await HubChecks.withFilesPaused { await hub.remove(item) }
        try LocalSmoke.check(!fm.fileExists(atPath: receiver.path) && HubSnapshot.grant(item) == nil,
                             "Uninstall left editor capture active")
        print("PASS  editor ZIP, explicit grant, event pair, replay and hook removal")
    }
}
