import Foundation

/// Synthetic workers exercise the actual process, grant, importer and retry path in LocalSmoke's disposable library.
enum HubMailProgressChecks {
    static func run() async throws {
        let fm = FileManager.default
        let mode = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: mode) }
        let fixture = #"""
        import json, os, sys, time
        from pathlib import Path
        request = json.load(sys.stdin)
        mode = Path(request["mode"])
        case = mode.read_text()
        root = Path(request["output"])
        previous = root / ".mail-state.json"
        proposal = root / ".mail-next.json"
        if case == "legacy":
            assert "PERSONOS_MAIL_CURSOR" not in os.environ and not previous.exists()
            raise SystemExit(0)
        assert os.environ["PERSONOS_MAIL_CURSOR"] == "1"
        assert "mailFields" not in request
        assert (os.environ.get("PERSONOS_MAIL_SUBJECT_ONLY") == "1") == (case != "calendar")
        if case == "calendar":
            assert not previous.exists()
            raise SystemExit(0)
        index = json.loads(previous.read_text())["state"]["page"] if previous.exists() else 0
        if case in ("missing", "symlink", "hardlink"):
            if case == "symlink":
                proposal.symlink_to(previous)
            if case == "hardlink":
                os.link(previous, proposal)
            raise SystemExit(0)
        owner = "b" * 64 if case == "different" else "a" * 64
        data = dict(version=1, owner=owner, state=dict(page=index+1), more=index==0)
        if case == "invalid":
            data["more"] = 1
        if case == "oversize":
            data["state"]["extra"] = "x" * (160 * 1024)
        proposal.write_text(json.dumps(data))
        if case == "fail":
            raise SystemExit(1)
        if case == "delayed":
            mode.write_text("ready")
            while mode.read_text() != "release":
                time.sleep(0.01)
        if case in ("delayed", "empty"):
            raise SystemExit(0)
        row = dict(source="gmail", account=owner, id="page-"+str(index), title="Fixture mail",
                   text="Synthetic mail", timestamp="2025-03-01T09:00:00Z")
        (root/"a.posfeed").write_text(json.dumps([row]))
        if case == "partial":
            (root/"b.posfeed").write_text("[{}]")
        """#
        func setup(_ slug: String, helper: Bool = true) throws -> HubEntry {
            let id = "mail-test-" + UUID().uuidString
            let digest = Library.hash(id)
            let path = HubStore.root.appendingPathComponent("packages/\(slug)/\(digest)")
            try fm.createDirectory(at: path, withIntermediateDirectories: true)
            try Data(fixture.utf8).write(to: path.appendingPathComponent("collect.py"))
            var files = ["shared/test/collect.py": Library.hash(fixture)]
            if helper {
                try Data().write(to: path.appendingPathComponent("mail_cursor.py"))
                files["shared/mail/mail_cursor.py"] = Library.hash("")
            }
            let runtime = HubRuntime(type: "python-worker-v1", extensions: nil, files: files)
            let package = HubPackage(id: slug, name: slug, version: "0.1.0", platforms: ["macos"],
                                     permissions: ["network"], sources: [slug], collection: ["scheduled"],
                                     capabilities: ["sync"], runtime: runtime)
            let source = HubSource(id: id, name: id, address: "", isDefault: false, issue: "")
            return HubEntry(id: id, package: package, source: source, installed: true, bundled: false,
                            canInstall: false, updateAvailable: false, reason: "", digest: digest, isLocal: true,
                            installedDigest: digest, installedVersion: package.version, installedExtensions: nil,
                            active: true, folder: nil, status: "")
        }
        func connect(_ item: HubEntry, feeds: String = "mail") throws -> HubSnapshot {
            try HubSnapshot.allow(item, options: ["mode": mode.path, "feeds": feeds, "mailFields": "subject"], credentials: [:])
            guard let grant = HubSnapshot.grant(item) else { throw LocalFailure("Missing test grant") }
            return grant
        }
        for (slug, helper, test) in [("gmail", false, "legacy"), ("other", true, "legacy"),
                                     ("zoho-office", true, "calendar"), ("microsoft-365", true, "calendar")] {
            var item = try setup(slug, helper: helper)
            if test == "calendar" {
                // Existing multi-feed installations still support per-feed mail privacy options.
                item.disclosure = HubDisclosure(reads: "Mailbox", saves: "Subject", example: "Fixture")
                try CollectorScopes.checkMailOptions(item)
            }
            try Data(test.utf8).write(to: mode)
            let report = try await connect(item, feeds: "calendar").scan(item)
            try LocalSmoke.check(!report.moreMail && report.checked == 0, "Unexpected mail feed for \(slug)")
            try HubSnapshot.revoke(item, hadSecret: false)
        }

        let item = try setup("gmail")
        let grant = try connect(item)
        try Data("begin".utf8).write(to: mode)
        let first = try await grant.scan(item)
        try LocalSmoke.check(first.moreMail && first.writes == 1, "First page did not schedule a continuation")
        guard let saved = HubSnapshot.grant(item)?.mailProgress else { throw LocalFailure("No saved mail progress") }
        for action in ["partial", "fail", "different", "missing", "invalid", "oversize", "symlink", "hardlink"] {
            try Data(action.utf8).write(to: mode)
            let result = try? await grant.scan(item)
            try LocalSmoke.check(result == nil, "Accepted mail failure \(action)")
            try LocalSmoke.check(HubSnapshot.grant(item)?.mailProgress == saved, "Advanced progress after \(action)")
        }
        try Data("retry".utf8).write(to: mode)
        let second = try await grant.scan(item)
        try LocalSmoke.check(!second.moreMail && second.checked == 1 && second.writes == 0 &&
                             HubSnapshot.grant(item)?.mailProgress != saved, "Failed to replay the partially archived page")
        func delayed() async throws -> Task<HubSnapshot.Report, Error> {
            try Data("delayed".utf8).write(to: mode)
            let task = Task { try await grant.scan(item) }
            for _ in 0..<200 {
                if try String(contentsOf: mode, encoding: .utf8) == "ready" { return task }
                try await Task.sleep(for: .milliseconds(25))
            }
            task.cancel()
            throw LocalFailure("Slow worker did not launch")
        }
        let stale = try await delayed()
        defer { stale.cancel() }
        try Data("empty".utf8).write(to: mode)
        // Complete a second scan before the first worker can return its proposal.
        _ = try await grant.scan(item)
        let advanced = HubSnapshot.grant(item)?.mailProgress
        try Data("release".utf8).write(to: mode)
        let staleReport = try? await stale.value
        try LocalSmoke.check(staleReport == nil && HubSnapshot.grant(item)?.mailProgress == advanced,
                             "Overlapping scans both committed")
        let late = try await delayed()
        defer { late.cancel() }
        try HubSnapshot.revoke(item, hadSecret: false)
        try LocalSmoke.check(HubSnapshot.grant(item) == nil, "Revoked mailbox retained progress")
        let fresh = try connect(item)
        try Data("release".utf8).write(to: mode)
        do {
            _ = try await late.value
            throw LocalFailure("Worker crossed a reconnect")
        } catch is CancellationError {}
        try LocalSmoke.check(HubSnapshot.grant(item)?.mailProgress == nil, "Previous mailbox leaked into new grant")
        try Data("empty".utf8).write(to: mode)
        let empty = try await fresh.scan(item)
        try LocalSmoke.check(empty.moreMail && empty.checked == 0, "Empty batch lost its continuation")
        try HubSnapshot.revoke(item, hadSecret: false)
        print("PASS  Mail grant scoping, page replay after partial archive, reconnect and empty pages")
    }
}
