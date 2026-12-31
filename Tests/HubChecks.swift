import Foundation
import Synchronization
import UserNotifications

enum HubChecks {
    @MainActor static func withFilesPaused(_ action: () async throws -> Void) async throws {
        let store = LocalStore.shared
        try await store.checkImport("files")
        try await store.access("files", enable: false)
        do {
            try await action()
        } catch {
            try await store.access("files", enable: true)
            throw error
        }
        try await store.access("files", enable: true)
    }

    @MainActor private static func checkNativeSources(_ entries: [HubEntry]) async throws {
        let store = LocalStore.shared
        for source in [ConnectedSource.mail, .contacts] {
            guard let entry = entries.first(where: { $0.package.id == source.id }),
                  case .connected(let kind) = entry.destination, kind == source, entry.isOfficial && entry.bundled else {
                throw LocalFailure("Expected a native, host-owned " + source.id)
            }
            let marker = "VerifiedSource" + (source == .mail ? "Message" : "Person")
            let url = source == .mail ? "message://%3Cxyz%40example.com%3E" : ""
            let first = ConnectedRecord(id: "same-id", title: marker, text: marker, url: url)
            let writes = try await store.saveConnected([first, first], source: source)
            let replay = try await store.saveConnected([first], source: source)
            let updated = ConnectedRecord(id: "same-id", title: marker, text: marker + " revision", url: url)
            let changes = try await store.saveConnected([updated], source: source)
            let matches = try await store.search(marker)
            try LocalSmoke.check(writes == 1 && replay == 0 && changes == 1 && matches.count == 1 &&
                                 matches[0].capture?.text == updated.text && matches[0].capture?.url == url,
                                 "Native archive failed to deduplicate, update or reopen " + source.id)
        }
        try LocalSmoke.check(Set(ConnectedSource.allCases) == [.mail, .contacts, .github],
                             "Retired direct account services must not be registered")
        let linked = HubBrowser(installedOnly: true).listing(entries, query: "GitHub", linked: [.github])
        try LocalSmoke.check(linked.services == [.github], "Keep existing GitHub connections manageable without the CLI")
        let repo = HubBrowser().listing(entries, query: "GitHub", githubAvailable: true)
        try LocalSmoke.check(repo.services.contains(.github), "Local service search missing GitHub")
        let unavailable = HubBrowser().listing(entries, query: "GitHub", githubAvailable: false)
        try LocalSmoke.check(!unavailable.services.contains(.github), "Unavailable GitHub service in search")
        try checkOnePassword(entries)
        print("PASS  native connection routing, archive writes, updates, replay and search")
    }

    private static func checkOnePassword(_ entries: [HubEntry]) throws {
        for browser in [HubBrowser(), HubBrowser(installedOnly: true)] {
            let listing = browser.listing(entries, query: "", onePasswordConnected: browser.installedOnly)
            let cards = listing.cards(in: .automation, order: .featured)
            let matches = cards.indices.filter { cards[$0].name == "1Password" }
            guard matches.count == 1, let index = matches.first, index < 4,
                  case .onePassword = cards[index] else {
                throw LocalFailure("Missing or duplicate native 1Password card in the first two rows")
            }
            for term in ["1password", "1 password", "One Password", "密码", "保险库", "登录项目"] {
                // A local tool must remain reachable without a catalog, CLI, or saved scope.
                let result = browser.listing([], query: term, onePasswordConnected: browser.installedOnly)
                let hits = result.cards(in: .automation, order: .name)
                try LocalSmoke.check(!result.isEmpty && result.categories == [.automation] && result.services.isEmpty &&
                                     hits.map(\.id) == [cards[index].id], "Missing 1Password search result for " + term)
            }
        }
        let menu = HubBrowser().listing([], query: "1Password", forCategoryMenu: true)
        try LocalSmoke.check(menu.categories == [.automation] &&
                             HubBrowser(installedOnly: true).listing([], query: "1Password").isEmpty &&
                             HubBrowser(category: .work).listing([], query: "1Password").isEmpty &&
                             HubBrowser(sourceID: "community").listing([], query: "1Password").isEmpty,
                             "1Password must follow the native category and market filters")
    }

    @MainActor private static func checkRetiredGoogle() async throws {
        let suite = "PersonOS.test.retired." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw LocalFailure("Missing test defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = Library.support.path
        let prefix = "connections." + Library.hash(home) + "."
        let sample = Data(#"{"scope":{"ids":["one"],"options":[]},"choices":[{"id":"one","name":"Example","group":"","detail":""}],"checked":1}"#.utf8)
        let pending = "remove-credentials"
        let other = "connections." + Library.hash(home + "/other") + ".gmail"
        defaults.set(sample, forKey: other)
        defaults.set(sample, forKey: prefix + "apple-mail")
        defaults.set(Data("invalid".utf8), forKey: prefix + "google-drive")
        let attempts = Mutex<[String]>([])
        let gmail = Library.hash(home + "/gmail")
        let erase: @Sendable (PAKeychain) throws -> Void = { vault in
            let first = attempts.withLock { keys in
                let first = !keys.contains(vault.account)
                keys.append(vault.account)
                return first
            }
            guard vault.service == "com.personos.local.google", !Thread.isMainThread else {
                throw LocalFailure("Wrong credential scope or blocking credential removal")
            }
            if vault.account == gmail && first { throw LocalFailure("Locked fixture") }
        }
        let store = ConnectedStore(defaults: defaults)
        await store.clearRetiredGoogle(erase)
        try LocalSmoke.check(attempts.withLock { $0.isEmpty }, "Missing or malformed grants must not access Keychain")
        defaults.set(sample, forKey: prefix + "gmail")
        defaults.set(pending, forKey: prefix + "google-calendar")
        await store.clearRetiredGoogle(erase)
        try LocalSmoke.check(defaults.string(forKey: prefix + "gmail") == pending &&
                             defaults.object(forKey: prefix + "google-calendar") == nil,
                             "Retired grants must discard the scope and retry only failed credential deletions")
        let restored = ConnectedStore(defaults: defaults)
        await restored.clearRetiredGoogle(erase)
        await restored.clearRetiredGoogle(erase)
        let expected = [Library.hash(home + "/google-calendar"), gmail, gmail]
        try LocalSmoke.check(attempts.withLock { $0.sorted() } == expected.sorted() && restored.linked == [.mail] &&
                             defaults.object(forKey: prefix + "gmail") == nil && defaults.data(forKey: other) == sample &&
                             defaults.data(forKey: prefix + "apple-mail") == sample,
                             "Retired credential cleanup must be idempotent and isolated per library and service")
    }

    @MainActor static func run() async throws {
        try await checkRetiredGoogle()
        let hub = HubStore.shared
        guard let startup = hub.start() else { throw LocalFailure("Missing initial Hub load") }
        var tour = WelcomeStory()
        try LocalSmoke.check(hub.busy && hub.entries.isEmpty && hub.start() == startup,
                             "Opening the market during unlock must join the same background load")
        await startup.value
        try LocalSmoke.check(!hub.busy && hub.start() == nil, "The ready Hub must not relaunch its worker")
        try LocalPickerCheck.run()
        try CopilotSessionChoiceCheck.run()
        try await RepositoryAuthorsCheck.run()
        try HubPublicationChecks.run()
        try HubReminderChecks.run()
        try CollectorScopes.check(hub.entries)
        try await HubMailProgressChecks.run()
        tour.populateCatalog(hub.entries)
        try LocalSmoke.check(hub.sources.count == 1 && hub.sources[0].isDefault, "Hub default \(hub.issue)")
        try LocalSmoke.check(hub.entries.count == 26 && hub.entries.allSatisfy {
            !$0.managementOnly && !$0.package.permissions.contains("network")
        }, "Unexpected account setup in the public catalog")
        guard let bookmark = hub.entries.first(where: { $0.package.id == "things" })?.bookmarkKey
        else { throw LocalFailure("Missing Things bookmark key") }
        hub.toggleBookmark(bookmark)
        try LocalSmoke.check(hub.isBookmarked(bookmark) && hub.bookmarkedEntries.map(\.package.id) == ["things"],
                             "The saved list should resolve only this public plugin")
        hub.toggleBookmark(bookmark)
        try LocalSmoke.check(!hub.isBookmarked(bookmark) && hub.bookmarkedEntries.isEmpty, "Remove the saved plugin")
        try await checkNativeSources(hub.entries)
        try checkConnectedPicker()
        let home = HubBrowser().listing(hub.entries, query: "")
        let installed = HubBrowser(installedOnly: true).listing(hub.entries, query: "")
        try LocalSmoke.check((home.groups[.other] ?? []).allSatisfy { $0.listing != nil },
                             "Every official collector should have a purpose")
        try LocalSmoke.check(installed.groups.values.joined().allSatisfy(\.bundled),
                             "Installed view leaked uninstalled collectors or previews")
        try await checkRetiredReceipts(source: hub.sources[0])
        for term in ["智能硬件", "Looki L1", "Rokid Glasses", "理想 Livis", "雷鸟 RayNeo", "暂未开放"] {
            try LocalSmoke.check(HubBrowser().listing(hub.entries, query: term).isEmpty &&
                                 HubBrowser(installedOnly: true).listing(hub.entries, query: term).isEmpty,
                                 "Retired hardware preview in market search: " + term)
        }
        let editors: Set<String> = ["cursor", "trae", "copilot"]
        try LocalSmoke.check(Set(home.agentPackages.map(\.package.id)) == editors &&
                             home.visible(home.agentPackages).isEmpty, "Lost or duplicated editor integrations")
        let assistantCount = LocalAgent.allCases.count + editors.count
        try LocalSmoke.check(tour.catalog.agents.count == assistantCount &&
                             Set(tour.catalog.agents.map(\.id)).count == assistantCount,
                             "The walkthrough must offer all session sources exactly once")
        let queries = [String(localized: "Agent 会话"), "Codex", "DSH", "Cursor", "TRAE", "Copilot"]
        let matches = queries.map { HubBrowser().listing(hub.entries, query: $0) }
        for result in [home, installed] + matches {
            let cards = result.cards(in: .assistant, order: .featured)
            guard case .agentSessions = cards.first, cards.count == 1,
                  cards.first?.name == String(localized: "Agent 会话") else {
                throw LocalFailure("Agent search must lead to one shared session page")
            }
        }
        let examples: [HubCategory: Set<String>] = [
            .messages: ["apple-mail", "apple-contacts", "weflow"], .organize: ["apple-planner", "things"],
            .reading: ["apple-notes", "browser", "obsidian", "logseq", "zotero-local", "calibre"],
            .imports: ["calendar-exports", "note-exports", "mail-exports", "file-import"],
            .work: ["git-activity"], .life: ["apple-health"], .automation: ["local-folder", "app-activity"]
        ]
        for (category, expected) in examples {
            let group = HubBrowser(category: category).listing(hub.entries, query: "")
            let ids = Set((group.groups[category] ?? []).map { $0.package.id })
            try LocalSmoke.check(expected.isSubset(of: ids) && group.categories == [category],
                                 "Incorrect category " + category.rawValue)
            let search = HubBrowser().listing(hub.entries, query: category.rawValue)
            try LocalSmoke.check(search.groups[category] == group.groups[category],
                                 "Searching a group must include entries beyond its preview")
        }
        for listing in [home, installed] {
            let cards = listing.cards(in: .organize, order: .featured)
            guard case .package(let planner) = cards.first, planner.package.id == "apple-planner" else {
                throw LocalFailure("Calendar & Reminders missing from the first organizer row")
            }
            try LocalSmoke.check(planner.bundled && !planner.canInstall && planner.native == .applePlanner &&
                                 !planner.needsExport && !planner.snapshotProfile && planner.matchesMarket("提醒事项") &&
                                 cards.filter { $0.name == planner.displayName }.count == 1,
                                 "Native calendar collector duplicated, routed as an import or unavailable")
        }
        try checkCodeCollectors(hub.entries)
        let localGit = hub.entries.filter { $0.snapshotUsesRepositories }
        try LocalSmoke.check(localGit.map { $0.package.id } == ["git-activity"] &&
                             localGit.allSatisfy { !$0.needsExport && !$0.snapshotUsesFile && $0.matchesMarket("本地仓库") },
                             "Repository picker misclassified as an export")
        try LocalSmoke.check(hub.entries.contains { $0.native == .browser && $0.matchesMarket("浏览器剪藏") },
                             "Browser clipper missing from market search")
        for term in ["微信读书", "WeRead", "浏览器历史", "history"] {
            try LocalSmoke.check(!hub.entries.contains { $0.native == .browser && $0.matchesMarket(term) },
                                 "Retired reading watcher returned in browser search")
        }
        guard var weflow = home.groups[.messages]?.first(where: { $0.package.id == "weflow" }) else {
            throw LocalFailure("Missing WeFlow community integration")
        }
        try LocalSmoke.check(weflow.isPersonalContribution && !weflow.isOfficial && weflow.bundled &&
                             weflow.native == .wechat && weflow.publisher().links?.code == HubPublisherLinks.official("weflow").code,
                             "WeFlow lost community attribution or native settings")
        weflow.contributor = nil
        try LocalSmoke.check(weflow.isPersonalContribution && !weflow.isOfficial &&
                             weflow.publisher().label.isEmpty && weflow.publisher().links != nil,
                             "Legacy WeFlow must keep its source link without a placeholder byline")
        weflow.contributor = "example"
        try LocalSmoke.check(weflow.isPersonalContribution && !weflow.isOfficial &&
                             weflow.publisher().label == "@example", "WeFlow contributor handle")
        weflow.publisherUnknown = true
        try LocalSmoke.check(!weflow.isPersonalContribution && !weflow.isOfficial && weflow.publisher().links == nil,
                             "Unknown package claimed WeFlow attribution")
        let complete = HubBrowser().listing(hub.entries, query: "", forCategoryMenu: true)
        try LocalSmoke.check(complete.categories.contains(.imports) && !home.categories.contains(.imports),
                             "File imports must stay reachable from the category menu")
        let automatic = HubBrowser().listing(hub.entries, query: "本地直连").groups.values.flatMap { $0 }
        try LocalSmoke.check(!automatic.isEmpty && automatic.allSatisfy { !$0.needsExport && $0.snapshotProfile } &&
                             HubBrowser().listing(hub.entries, query: "账号直连").isEmpty,
                             "Only local collectors should match a direct connection search")
        try LocalSmoke.check(home.groups.filter { $0.key != .imports }.values.joined().allSatisfy { !$0.needsExport },
                             "An export leaked into scheduled services")
        try await credentialLifecycle()
        print("PASS  content categories, direct versus export, automatic renewal and installed scope")
        guard let profile = hub.entries.first(where: { $0.package.id == "note-exports" && $0.canInstall })
        else { throw LocalFailure("Missing offline profile") }
        await hub.install(profile)
        guard let entry = hub.entries.first(where: { $0.id == profile.id && $0.installed && !$0.active })
        else { throw LocalFailure("Install must not start a scan " + hub.issue) }

        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("exports-\(UUID().uuidString)")
        let child = folder.appendingPathComponent("child")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        for path in ["note.md", ".hidden.md", "other.csv", "child/nested.md"] {
            try Data("# Synthetic \(path)\nTest note.".utf8).write(to: folder.appendingPathComponent(path))
        }
        try fm.createSymbolicLink(at: folder.appendingPathComponent("link.md"),
                                  withDestinationURL: child.appendingPathComponent("nested.md"))
        try await withFilesPaused {
            await hub.connect(entry, folder: folder)
            try LocalSmoke.check(hub.issue.contains("设置 → 访问权限") && !hub.busy && HubFolder.grant(entry) == nil,
                                 "Paused file access must block folder grants and explain how to resume")
        }
        await hub.connect(entry, folder: folder)
        for _ in 0..<200 {
            if hub.entries.first(where: { $0.id == entry.id })?.status.contains("已检查") == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let status = hub.entries.first(where: { $0.id == entry.id })?.status ?? ""
        try LocalSmoke.check(status.contains("新增或更新 1 条"), "Profile import \(status) \(hub.issue)")
        guard let grant = HubFolder.grant(entry) else { throw LocalFailure("Missing grant") }
        let restored = HubStore()
        await restored.start()?.value
        let saved = restored.entries.first { $0.id == entry.id }
        try LocalSmoke.check(saved?.active == true && saved?.folder == grant.path && saved?.status == "",
                             "Background listing must restore a valid grant without starting collection")
        let replay = try await verifyReplay(entry, grant: grant, file: "note.md", marker: "Synthetic note.md")
        try Data("# New\nScheduled entry".utf8).write(to: folder.appendingPathComponent("new.markdown"))
        let next = try await grant.scan(entry, previous: replay.checkpoint)
        try LocalSmoke.check(next.writes == 1 && next.checkpoint.count == 2, "Incremental collection")
        try await withFilesPaused {
            await hub.disconnect(entry)
            try LocalSmoke.check(hub.issue.isEmpty && HubFolder.grant(entry) == nil,
                                 "Pausing files must not prevent revoking a folder grant")
        }
        try await verifyRevocation(entry, grant: grant)
        await hub.remove(entry)
        try LocalSmoke.check(hub.entries.contains { $0.id == profile.id && !$0.installed }, "Uninstall")
        // Developers can still install a scheduled feed without advertising it in the market.
        let manifest = URL(fileURLWithPath: "Hub/connectors/task-feed/connector.json")
        guard let package = await hub.local(manifest), package.isLocal, package.canInstall, package.folderProfile
        else { throw LocalFailure("Missing local scheduled job collector " + hub.issue) }
        await hub.install(package)
        guard let task = hub.entries.first(where: { $0.id == package.id && $0.installed }),
              HubBrowser(installedOnly: true).listing(hub.entries, query: "task-feed")
                  .groups.values.joined().contains(where: { $0.id == task.id }) else {
            throw LocalFailure("A local task feed must remain manageable " + hub.issue)
        }
        let feed = folder.appendingPathComponent("tasks.posfeed")
        let batch = #"[{"source":"calendar","account":"sample","id":"one","title":"Meet","text":"Garden","timestamp":"2026-05-01T08:00:00Z"}]"#
        try Data(batch.utf8).write(to: feed)
        await hub.connect(task, folder: folder)
        for _ in 0..<200 {
            if hub.entries.first(where: { $0.id == task.id })?.status.contains("已检查") == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let active = hub.entries.first(where: { $0.id == task.id }),
              let permission = HubFolder.grant(active), active.status.contains("新增或更新 1 条") else {
            throw LocalFailure("Scheduled task ingestion " + hub.issue)
        }
        try await verifyReplay(active, grant: permission, file: "tasks.posfeed", marker: "[calendar]\nGarden")
        try Data(batch.replacingOccurrences(of: "Garden", with: "Park").utf8).write(to: feed)
        let edited = try await permission.scan(active, previous: [:])
        try LocalSmoke.check(edited.writes == 1, "Task update")
        try Data("[]".utf8).write(to: feed)
        let empty = try await permission.scan(active, previous: [:])
        try LocalSmoke.check(empty.writes == 0 && empty.failures == 0, "Empty task window")
        await hub.remove(active)
        try await verifyRevocation(active, grant: permission)
        try await remainingFileProfiles(hub, root: folder)
        let fixtures = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("fixtures")
        try await snapshotFeeds(hub, root: fixtures.appendingPathComponent("feeds"), scratch: folder)
        try await CollectorScopes.checkVault(hub, fixtures: fixtures, scratch: folder)
        try await CollectorScopes.checkHook(hub, fixtures: fixtures)
        // Keep the old chat export worker exercisable without advertising it in the market.
        let telegram = URL(fileURLWithPath: "Hub/connectors/telegram/connector.json")
        guard let preview = await hub.local(telegram), preview.isLocal, preview.snapshotProfile, preview.canInstall
        else { throw LocalFailure("Missing snapshot preview " + hub.issue) }
        await hub.install(preview)
        guard let worker = hub.entries.first(where: { $0.id == preview.id && $0.installed && !$0.active })
        else { throw LocalFailure("Snapshot activated during installation " + hub.issue) }
        let source = folder.appendingPathComponent("chat.json")
        let payload = #"{"type":"personal_chat","name":"Garden","id":331,"messages":[{"type":"message","id":91,"text":"Plant basil.","from":"Botanist","date_unixtime":"1764414000"}]}"#
        try Data(payload.utf8).write(to: source)
        var selection = worker.validatedInput(source)
        try LocalSmoke.check(selection.input == source && selection.issue.isEmpty, "Valid file was rejected")
        selection = worker.validatedInput(folder.appendingPathComponent("link.md"))
        try LocalSmoke.check(selection.input == nil && !selection.issue.isEmpty,
                             "Selecting a link must clear the previously accepted file")
        let options = ["input": source.path, "account": "test"]
        try await withFilesPaused {
            await hub.connectSnapshot(worker, options: options, credentials: [:])
            try LocalSmoke.check(hub.issue.contains("设置 → 访问权限") && !hub.busy && HubSnapshot.grant(worker) == nil,
                                 "Paused file access must block snapshot grants and explain how to resume")
        }
        await hub.connectSnapshot(worker, options: options, credentials: [:])
        for _ in 0..<180 {
            if hub.entries.first(where: { $0.id == worker.id })?.status.contains("已检查") == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let summary = hub.entries.first(where: { $0.id == worker.id })?.status ?? ""
        try LocalSmoke.check(summary.contains("新增或更新 1 条"), "Snapshot import \(summary) \(hub.issue)")
        guard let job = HubSnapshot.grant(worker) else { throw LocalFailure("Missing job permission") }
        try LocalSmoke.check(HubSnapshot.Report().summary.contains("没有符合条件"), "Empty feed was reported as up to date")
        let duplicate = try await job.scan(worker)
        try LocalSmoke.check(duplicate.checked == 1 && duplicate.writes == 0 && duplicate.summary.contains("已是最新"), "Snapshot replay duplicated a record")
        try Data(payload.replacingOccurrences(of: "basil", with: "mint").utf8).write(to: source)
        let changed = try await job.scan(worker)
        try LocalSmoke.check(changed.checked == 1 && changed.writes == 1, "Snapshot edit was not applied")
        let module = HubStore.root.appendingPathComponent("packages/telegram/\(worker.digest)/collect.py")
        try Data("raise SystemExit(0)".utf8).write(to: module)
        do {
            _ = try await job.scan(worker)
            throw LocalFailure("Tampered snapshot ran")
        } catch let error as LocalFailure where error.message.contains("插件内容已变化") {}
        await hub.disconnect(worker)
        try LocalSmoke.check(HubSnapshot.grant(worker) == nil, "Snapshot grant was not removed")
        await hub.remove(worker)
        print("PASS  Snapshot package, explicit consent, local export, edit, replay, tamper and revoke")
        print("PASS  Offline Hub, install, consent, scheduled import, task updates, scope and disconnect")
    }

    /// Restore receipts in the smoke library without copying, installing or launching their workers.
    @MainActor private static func checkRetiredReceipts(source: HubSource) async throws {
        let groups: [String: HubCategory] = ["trello": .organize, "bear": .reading, "lichess": .life, "mastodon": .messages]
        let directory = HubStore.root.appendingPathComponent("installed")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var fixtures = [URL]()
        defer { for url in fixtures { try? FileManager.default.removeItem(at: url) } }
        let origin = try JSONSerialization.jsonObject(with: JSONEncoder().encode(source))
        for slug in groups.keys {
            let file = URL(fileURLWithPath: "Hub/connectors/\(slug)/connector.json")
            let package = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
            let receipt: [String: Any] = ["source": origin, "package": package, "listing": NSNull(), "digest": "fixture-" + slug]
            let path = directory.appendingPathComponent(slug + ".json")
            try JSONSerialization.data(withJSONObject: receipt).write(to: path, options: .withoutOverwriting)
            fixtures.append(path)
        }
        let restored = HubStore()
        await restored.start()?.value
        for (slug, group) in groups {
            guard let item = restored.entries.first(where: { $0.package.id == slug }) else {
                throw LocalFailure("Lost installed receipt for " + slug)
            }
            let retained = HubBrowser(installedOnly: true).listing([item], query: slug)
            try LocalSmoke.check(item.installed && !item.active && item.managementOnly && !item.canInstall &&
                                 item.bookmarkKey == nil && item.canSyncTrello == (slug == "trello") &&
                                 item.scope == (slug == "bear" ? .local : .standard) &&
                                 HubBrowser().listing([item], query: slug).isEmpty && retained.groups[group] == [item],
                                 "Retired collector must remain manageable only in Installed: " + slug)
            restored.clearIssue()
            await restored.connectSnapshot(item, options: [:], credentials: [:])
            try LocalSmoke.check(!restored.issue.isEmpty && HubSnapshot.grant(item) == nil,
                                 "A retired collector accepted a new grant: " + slug)
        }
    }

    private static func checkCodeCollectors(_ entries: [HubEntry]) throws {
        guard let local = entries.first(where: { $0.codeCollector == .local }) else {
            throw LocalFailure("Missing local repository reader")
        }
        let hosts = try [CodeCollector.github, .notices, .gitlab, .bitbucket].map {
            try CollectorScopes.legacy($0.rawValue, source: local.source)
        }
        let mixed = entries + hosts
        for query in ["", "本地仓库", "Git Activity"] {
            let work = HubBrowser().listing(mixed, query: query).cards(in: .work, order: .name)
            try LocalSmoke.check(work.map(\.name) == ["Git"], "Only local version control belongs in discovery")
        }
        let installed = HubBrowser(installedOnly: true).listing(mixed, query: "")
        try LocalSmoke.check(installed.cards(in: .work, order: .name).map(\.name) == ["Bitbucket", "GitHub", "GitLab"],
                             "Existing repository accounts must stay manageable without duplicate GitHub notices")
        for host in hosts {
            guard let family = host.codeCollector else { throw LocalFailure("Missing legacy repository family") }
            let channels = host.codeSections(in: mixed)
            try LocalSmoke.check(channels.compactMap(\.codeCollector) == family.sections &&
                                 channels.last?.id == local.id && HubBrowser(selectedID: host.id).isShowing(local, in: mixed),
                                 "A legacy account lost access to the shared repository picker")
            try LocalSmoke.check(host.supportsGitLabInstance == (family == .gitlab), "GitLab server picker changed scope")
        }
        let source = HubSource(id: "extra", name: "Extra", address: "", isDefault: false, issue: "")
        let foreign = try CollectorScopes.legacy("github", source: source)
        try LocalSmoke.check(foreign.codeCollector == nil, "Third-party package joined the default code group")
        print("PASS  local repositories, retained accounts and independent GitLab settings")
    }

    /// Match the Hub inventory to outputs from the packaged workers, then use the real importer twice.
    @MainActor private static func snapshotFeeds(_ hub: HubStore, root: URL, scratch: URL) async throws {
        let fm = FileManager.default
        let expected = Set(hub.entries.filter { $0.source.isDefault && $0.snapshotProfile }.map { $0.package.id })
        let folders = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        try LocalSmoke.check(!expected.isEmpty && Set(folders.map(\.lastPathComponent)) == expected,
                             "Snapshot tests and the default market differ")
        var files = [URL](), count = 0
        for folder in folders {
            let outputs = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            try LocalSmoke.check(!outputs.isEmpty, "Missing output from " + folder.lastPathComponent)
            for output in outputs {
                let file = scratch.appendingPathComponent("\(folder.lastPathComponent)-\(output.lastPathComponent)")
                try fm.copyItem(at: output, to: file)
                let rows = try JSONDecoder().decode([[String: String]].self, from: Data(contentsOf: file))
                try LocalSmoke.check(!rows.isEmpty, "Empty record set from " + folder.lastPathComponent)
                count += rows.count
                files.append(file)
            }
        }
        let store = LocalStore.shared
        let plan = try await ImportPlan.prepare(.format(.taskFeed), files, store: store, singleFile: true)
        try LocalSmoke.check(plan.newCount == count && plan.skipped == 0 && plan.duplicates == 0,
                             "Dropped or conflicting worker records \(plan.newCount)/\(count) \(plan.issue)")
        let receipt = try await plan.commit(store: store)
        try LocalSmoke.check(receipt.added == count && receipt.failed == 0 && receipt.skipped == 0,
                             "Snapshot archive writes \(receipt.added)/\(count)")
        let retry = try await ImportPlan.prepare(.format(.taskFeed), files, store: store, singleFile: true)
        try LocalSmoke.check(retry.duplicates == count && retry.total == 0 && retry.skipped == 0,
                             "Repeated worker output was not deduplicated")
        print("PASS  \(expected.count) packaged collectors, \(count) synthetic archive writes, no replay changes")
    }

    @discardableResult
    private static func verifyReplay(_ item: HubEntry, grant: HubFolder, file: String, marker: String) async throws
        -> HubFolder.Report {
        let slug = item.package.id
        let saved = try await LocalStore.shared.search(marker)
        guard saved.count == 1, let record = saved.first?.capture, record.text.contains(marker),
              let itemID = record.itemID else { throw LocalFailure("Missing or duplicate saved record for \(slug)") }
        // Force a full rescan to exercise archive deduplication even after losing the folder checkpoint.
        let replay = try await grant.scan(item, previous: [:])
        try LocalSmoke.check(replay.writes == 0 && replay.failures == 0 && Array(replay.checkpoint.keys) == [file],
                             "Unexpected files, errors or writes on replay for \(slug)")
        let repeated = try await LocalStore.shared.search(marker)
        try LocalSmoke.check(repeated.count == 1 && repeated.first?.capture?.itemID == itemID,
                             "Replay changed the stored identity for \(slug)")
        return replay
    }

    private static func verifyRevocation(_ item: HubEntry, grant: HubFolder) async throws {
        try LocalSmoke.check(HubFolder.grant(item) == nil, "Folder grant survived for \(item.package.id)")
        do {
            _ = try await grant.scan(item, previous: [:])
            throw LocalFailure("Stale grant still active for \(item.package.id)")
        } catch let error as LocalFailure where error.message.contains("授权") {}
    }

    @MainActor private static func remainingFileProfiles(_ hub: HubStore, root: URL) async throws {
        let samples: [(slug: String, file: String, marker: String, body: String)] = [
            ("calendar-exports", "meeting.ics", "Orchard planning", """
                BEGIN:VCALENDAR
                VERSION:2.0
                BEGIN:VEVENT
                UID:orchard@example.invalid
                DTSTART:20260501T080000Z
                SUMMARY:Orchard planning
                END:VEVENT
                END:VCALENDAR
                """),
            ("contact-exports", "person.vcf", "Meadow Nursery", """
                BEGIN:VCARD
                VERSION:3.0
                FN:Sample Gardener
                ORG:Meadow Nursery
                EMAIL:gardener@example.invalid
                END:VCARD
                """),
            ("mail-exports", "letter.eml", "Seed inventory", """
                From: Sender <sender@example.invalid>
                To: Reader <reader@example.invalid>
                Subject: Spring update
                Date: Fri, 1 May 2026 08:00:00 +0000
                Message-ID: <inventory@example.invalid>
                Content-Type: text/plain; charset=UTF-8

                Seed inventory is ready.
                """),
            ("table-exports", "plants.csv", "Purple sage", "title,body\nPlants,Purple sage\n"),
            ("transcript-exports", "captions.vtt", "Water the seedlings",
             "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nWater the seedlings.\n")
        ]
        let official = hub.entries.filter { $0.source.isDefault && $0.folderProfile }.map { $0.package.id }
        let covered = Set(samples.map { $0.slug } + ["note-exports"])
        try LocalSmoke.check(Set(official) == covered, "Missing or stale Hub file profile samples")
        for sample in samples {
            guard let profile = hub.entries.first(where: { $0.package.id == sample.slug && $0.canInstall })
            else { throw LocalFailure("Cannot install \(sample.slug)") }
            await hub.install(profile)
            guard let entry = hub.entries.first(where: { $0.id == profile.id && $0.installed && !$0.active }),
                  HubFolder.grant(entry) == nil else { throw LocalFailure("Install \(sample.slug) \(hub.issue)") }
            let folder = root.appendingPathComponent(sample.slug)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data(sample.body.utf8).write(to: folder.appendingPathComponent(sample.file))
            await hub.connect(entry, folder: folder)
            for _ in 0..<200 {
                if hub.entries.first(where: { $0.id == entry.id })?.status.contains("已检查") == true { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard let active = hub.entries.first(where: { $0.id == entry.id && $0.active }),
                  let grant = HubFolder.grant(active), active.status.contains("新增或更新 1 条") else {
                let status = hub.entries.first(where: { $0.id == entry.id })?.status ?? ""
                throw LocalFailure("First scan \(sample.slug) \(status) \(hub.issue)")
            }
            try await verifyReplay(active, grant: grant, file: sample.file, marker: sample.marker)
            await hub.disconnect(active)
            try await verifyRevocation(active, grant: grant)
            await hub.remove(active)
            try LocalSmoke.check(hub.entries.contains { $0.id == entry.id && !$0.installed }, "Uninstall \(sample.slug)")
        }
        print("PASS  All \(covered.count) Hub file profiles saved records, replayed without duplicates and revoked access")
    }

    private static func credentialLifecycle() async throws {
        let pipe = Pipe()
        let result = fcntl(pipe.fileHandleForReading.fileDescriptor, F_SETFL, O_NONBLOCK)
        try LocalSmoke.check(result == 0, "Nonblocking token pipe")
        var rotation = HubRotation()
        var received = [String]()
        for chunk in [#"{"refreshToken":"#, #""new-1"}"# + "\n"] {
            try pipe.fileHandleForWriting.write(contentsOf: Data(chunk.utf8))
            try rotation.drain(pipe) { received.append($0) }
        }
        try pipe.fileHandleForWriting.close()
        try rotation.drain(pipe, atEnd: true) { received.append($0) }
        try LocalSmoke.check(received == ["new-1"], "Rotation not saved immediately")
        for bad in ["{}", "[]", "extra", String(repeating: "a", count: 8193), #"{"refreshToken":"ok","log":"unexpected"}"#] {
            var update = HubRotation()
            var blocked = false
            do { _ = try update.consume(Data((bad + "\n").utf8), atEnd: true) } catch { blocked = true }
            try LocalSmoke.check(blocked, "Non-credential output was accepted")
        }
        let grant = ["client_id": UUID().uuidString, "tenant": "common", "account": "fixture",
                     "feeds": "mail,todo", "refreshToken": "previous+token/"]
        let login = GraphLogin { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            try LocalSmoke.check(request.httpMethod == "POST" && request.url?.host == "login.microsoftonline.com" &&
                body.contains("previous%2Btoken%2F") && body.contains("Mail") && !body.contains("Calendars"),
                "Refresh destination or scope changed")
            return Data(#"{"access_token":"short","refresh_token":"renewed"}"#.utf8)
        }
        let exchange = try await login.renew(grant)
        try LocalSmoke.check(exchange.payload == ["token":"short", "account":"fixture", "feeds":"mail,todo"] &&
            exchange.replacement?["refreshToken"] == "renewed", "Graph renewable secret leaked to worker")
        var invalid = grant
        invalid["tenant"] = "untrusted.invalid"
        var denied = false
        do { _ = try await login.renew(invalid) } catch { denied = true }
        try LocalSmoke.check(denied, "Invalid tenant accepted")
    }
}

enum HubReminderChecks {
    @MainActor static func run() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var policy = HubUpdatePolicy()
        try LocalSmoke.check(policy.delay(at: start) == 0 && !policy.notifications,
                             "A fresh account is due for a background check without requesting notifications")
        policy.checked(at: start, success: true)
        try LocalSmoke.check(policy.delay(at: start) == 21_600 &&
                             policy.delay(at: start.addingTimeInterval(21_601)) == 0,
                             "The six-hour deadline survives sleep")
        policy.intervalHours = 12
        try LocalSmoke.check(policy.delay(at: start) == 43_200 &&
                             policy.delay(at: start.addingTimeInterval(-60)) == 0, "Changed period and clock rollback")
        let failure = start.addingTimeInterval(44_000)
        policy.checked(at: failure, success: false)
        try LocalSmoke.check(policy.lastCheck == start && policy.delay(at: failure) == 1_800,
                             "A failed refresh keeps the last successful time and backs off")
        policy.checked(at: failure, success: true, partialFailure: true)
        try LocalSmoke.check(policy.lastCheck == failure && policy.delay(at: failure) == 1_800,
                             "Partial success retries the unavailable market")
        let sample = try HubPublicationChecks.sample()
        let releases = HubUpdatePolicy.releases(in: [sample, sample])
        try LocalSmoke.check(releases == [sample.id: "1.1.0"] && policy.pendingAlerts(releases).isEmpty,
                             "One row per source and package with notifications off by default")
        policy.notifications = true
        try LocalSmoke.check(policy.pendingAlerts(releases) == releases, "Opted-in release is eligible")
        policy.markNotified(releases)
        try LocalSmoke.check(policy.unseen(releases) == releases && policy.pendingAlerts(releases).isEmpty,
                             "Notification delivery never marks a release read")
        policy.markSeen(releases)
        let suite = "personos.hub.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        policy.save(to: defaults, key: "updates")
        var restored = HubUpdatePolicy.read(from: defaults, key: "updates")
        try LocalSmoke.check(restored == policy && restored.unseen(releases).isEmpty,
                             "Restart preserves dismissed alerts and the automatic checking preference")
        let independent = ["independent/reading": "1.1.0"]
        try LocalSmoke.check(restored.unseen(independent) == independent, "Markets have distinct release histories")
        let later = [sample.id: "1.10.0"]
        try LocalSmoke.check(restored.pendingAlerts(later) == later, "A newer target can trigger a new reminder")
        restored.markSeen(later)
        try LocalSmoke.check(restored.unseen([sample.id: "1.9.0"]).isEmpty, "A stale source cannot resurrect an alert")
        restored.automatic = false
        try LocalSmoke.check(restored.delay(at: failure) == nil && restored.pendingAlerts(independent).isEmpty,
                             "Disabling automatic checks stops the schedule and background alerts")
        guard let first = HubUpdateNotifications.request(count: 1), let newer = HubUpdateNotifications.request(count: 2)
        else { throw LocalFailure("Missing update request") }
        try LocalSmoke.check(HubUpdateNotifications.request(count: 0) == nil &&
                             first.identifier == newer.identifier && first.content.sound == nil &&
                             first.content.badge == nil && first.content.userInfo.isEmpty &&
                             !first.content.body.contains(sample.package.name) && newer.content.body.contains("2"),
                             "One quiet system notification shows only the count")
        print("PASS  Market deadlines, retry, seen versions, independent sources and aggregate notifications")
    }
}

enum HubPublicationChecks {
    static func sample() throws -> HubEntry {
        let fixture = """
        {
          "id":"catalog/reading", "active":true, "status":"", "reason":"",
          "package":{"id":"reading","name":"读书划线","version":"1.1.0","platforms":["macos"],
                     "permissions":["local-client","network"],"sources":["books"],"collection":["scheduled"],
                     "capabilities":["sync"],"runtime":{"type":"python-worker-v1","files":{"connectors/reading/collect.py":"abc"}}},
          "source":{"id":"catalog","name":"PersonOS Hub","address":"https://github.com/2049lab/personos-hub",
                    "isDefault":true,"issue":""},
          "installed":true,"bundled":false,"canInstall":true,"updateAvailable":true,"isLocal":false,
          "digest":"abc","listingDigest":"release-2","publisherUnknown":false,"installedVersion":"1.0.0","installedPermissions":["local-client"],
          "installedDisclosure":{"reads":"最近读过的书","saves":"书名和阅读进度","example":"海边的风 · 42%"},
          "disclosure":{"reads":"最近读过的书和划线","saves":"书名、阅读进度和划线原文","example":"海边的风 · 第三章 · 潮汐在夜里变换方向"},
          "listing":{"publisher":"SampleReader","repository":"https://github.com/SampleReader/reading",
                     "directory":"packages/books","revision":"1234567890123456789012345678901234567890",
                     "version":"1.1.0","digest":"abc"}
        }
        """
        return try JSONDecoder().decode(HubEntry.self, from: Data(fixture.utf8))
    }

    static func run() throws {
        let draft = HubSubmission(repository: " https://github.com/SampleReader/reading.git/ ", collector: "reading-log",
                                  release: "reader/v1.1.0+1", directory: "packages/books")
        guard let url = draft.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let parameters = parts.queryItems else { throw LocalFailure("Missing publish form") }
        let fields = Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0.value ?? "") })
        try LocalSmoke.check(parts.host == "github.com" && parts.path == "/2049lab/personos-hub/issues/new" &&
                            !url.absoluteString.contains("+") && fields == [
                                "template": "publish.yml", "repository": "https://github.com/SampleReader/reading",
                                "collector": "reading-log", "release": draft.release, "directory": draft.directory
                            ], "Only user-entered publication fields may be forwarded to GitHub")
        var initial = HubSubmission(repository: draft.repository, collector: draft.collector)
        try LocalSmoke.check(initial.url?.query?.contains("release=latest") == true &&
                             initial.url?.query?.contains("directory=") == false, "Root package at latest release")
        for invalid in ["../books", "/books", "books/.git/private", "apps//books", "."] {
            initial.directory = invalid
            try LocalSmoke.check(initial.url == nil, "Relative publication path only")
        }
        for invalid in ["https://github.com.example.invalid/u/pkg", "https://u@github.com/u/pkg",
                        "https://github.com/u/pkg?secret=example", "https://github.com/u/pkg#main"] {
            try LocalSmoke.check(HubSubmission(repository: invalid, collector: "reader").url == nil,
                                 "Do not submit credentials, query parameters or alternate hosts")
        }
        var item = try sample()
        let source = "https://github.com/SampleReader/reading"
        let communityKey = item.bookmarkKey
        try LocalSmoke.check(communityKey == "reading:samplereader/reading/packages/books" &&
                             !item.isOfficial && item.publisher().label == "@SampleReader" &&
                             HubReview.install(item).action == String(localized: "更新"),
                             "Show an accountable publisher and an explicit update action")
        let links = item.publisher().links
        try LocalSmoke.check(item.publisher().label.contains("@SampleReader") && item.matchesMarket("samplereader 划线") &&
                             links?.code.absoluteString == source + "/tree/1234567890123456789012345678901234567890/packages/books" &&
                             links?.history.absoluteString == source + "/releases" && links?.feedback.absoluteString == source + "/issues",
                             "An indexed release must preserve its publisher and pinned upstream path")
        try LocalSmoke.check(item.listingDigest == "release-2" && item.addedPermissions == ["network"] &&
                             item.collectionScopeChanged && item.marketVersion == "1.0.0 → 1.1.0",
                             "Review must identify changed access and disclosure")
        item.installedListing = HubPublication(publisher: "SampleReader", repository: source, directory: "",
                                                revision: "old", version: "1.0.0", digest: "old")
        try LocalSmoke.check(item.publisher(useInstalled: true).links?.code.absoluteString == source + "/tree/old",
                             "Installed release actions must use the installed revision")
        item.publisherUnknown = true
        try LocalSmoke.check(item.publisher().links == nil && item.bookmarkKey == nil && !item.publisher().label.contains("官方"),
                             "Missing provenance cannot be presented as official")
        item.publisherUnknown = false
        item.listing = nil
        try LocalSmoke.check(!item.isOfficial && item.bookmarkKey == nil,
                             "An installed community release must not inherit official status or bookmarks")
        item.installedListing = nil
        item.publicationIssue = "Origin changed"
        try LocalSmoke.check(!item.isOfficial && item.bookmarkKey == nil, "A disputed origin cannot be official")
        item.publicationIssue = nil
        item.publisherUnknown = nil
        try LocalSmoke.check(!item.isOfficial, "Missing host provenance cannot imply official status")
        item.publisherUnknown = false
        try LocalSmoke.check(item.isOfficial && item.publisher().label == String(localized: "官方") &&
                             item.bookmarkKey == "reading:2049lab/personos-hub/connectors/reading" &&
                             item.bookmarkKey != communityKey,
                             "The official bookmark must remain separate from an independent release with the same ID")
        var retired = item
        retired.unlisted = true
        let mine = HubBrowser(installedOnly: true).listing([retired], query: "读书划线")
        try LocalSmoke.check(!retired.isOfficial && retired.bookmarkKey == nil &&
                             HubBrowser().listing([retired], query: "读书划线").isEmpty &&
                             mine.updates == [retired], "An unlisted receipt is only accessible from Installed")
        let official = "https://github.com/2049lab/personos-hub"
        try LocalSmoke.check(item.publisher().links?.code.absoluteString == official + "/tree/main/connectors/reading" &&
                             item.publisher().links?.history.absoluteString == official + "/commits/main/connectors/reading" &&
                             item.publisher().links?.feedback.absoluteString == official + "/issues/new?template=problem.yml",
                             "Official packages link to their own source, history and issue form")
        let external = HubSource(id: "extra", name: "Extra", address: "", isDefault: false, issue: "")
        for local in [true, false] {
            let copy = HubEntry(id: "extra/reading", package: item.package, source: external, installed: false,
                                bundled: false, canInstall: true, updateAvailable: false, reason: "", digest: item.digest,
                                isLocal: local, installedDigest: nil, installedVersion: nil, installedExtensions: nil,
                                active: false, status: "", listing: try sample().listing)
            try LocalSmoke.check(!copy.isOfficial && copy.bookmarkKey == nil && copy.publisher().links == nil &&
                                 copy.publisher().label.contains(local ? "本地" : "外部"),
                                 "External packages cannot claim default market attribution")
        }
    }
}

extension HubChecks {
    @MainActor private static func checkConnectedPicker() throws {
        let mail = [
            ConnectedChoice(id: "a", name: "Inbox", group: "Work"),
            ConnectedChoice(id: "b", name: "Inbox", group: "Personal"),
            ConnectedChoice(id: "c", name: "Sent", group: "Work"),
        ]
        let draft = ConnectedSelection(ids: ["a", "b"], options: ["sender"])
        let valid = ConnectedPanel.initialSelection(.mail, rows: [mail[0], mail[2]], previous: draft)
        try LocalSmoke.check(valid == ConnectedSelection(ids: ["a"], options: ["sender"]),
                             "Refreshing a missing mailbox must retain other explicit choices")
        let none = ConnectedPanel.initialSelection(.mail, rows: [mail[2]], previous: draft)
        try LocalSmoke.check(none == ConnectedSelection(), "Never transfer the sender option to replacement mailboxes")
        let matches = ConnectedChoiceGroup.groups(mail, matching: "  inbox   work  ")
        try LocalSmoke.check(matches.flatMap(\.rows) == [mail[0]], "Find the right inbox using both account and name")
        let person = ConnectedChoice(id: "private-id", name: "Sam", group: "Contacts", detail: "Example")
        try LocalSmoke.check(ConnectedChoiceGroup.groups([person], matching: "Sam Example").count == 1 &&
                             ConnectedChoiceGroup.groups([person], matching: "private-id").isEmpty,
                             "Contact search should match visible labels only")
        let selected = ConnectedChoiceGroup.groups(mail, selected: draft.ids)
        try LocalSmoke.check(selected.flatMap(\.rows) == [mail[0], mail[1]], "Review checked items from multiple accounts")
    }
}
