import SwiftUI

/// Link the actual desktop sources, but never create a delegate, model or a service.
@main enum MacLocalizationAppCheck {
    @MainActor static func main() {
        let language = LocalizationProbe.language()
        guard let path = CommandLine.arguments.dropFirst(2).first else {
            LocalizationProbe.fail("Expected a disposable output directory")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let english = language == "en"
        func verify(_ label: String) { LocalizationProbe.verify(label, english: english) }
        for section in SectionID.allCases {
            LocalizationProbe.require(SectionID(storedTitle: section.rawValue) == section, "Navigation raw value changed")
            verify(section.title)
        }
        LocalizationProbe.require(SectionID(storedTitle: "知识库") == .memory, "Legacy section not recognized")
        for pane in SettingsPane.allCases { verify(pane.title) }
        for source in PersonalHostSource.allCases {
            verify(source.title)
            LocalizationProbe.require(DesktopLabels.source(source.storageTitle) == source.title, "Personal host label mismatch")
        }
        LocalizationProbe.require(PersonalHostSource.events.storageTitle == "Apple 日历", "Stored calendar title changed")
        for format in ImportFormat.allCases { verify(format.displayTitle) }
        verify(DesktopLabels.source("知识卡片"))
        verify(DesktopLabels.nodeError("请先配对接收端。"))
        verify(HubCatalogLabels.message("插件未安装。"))
        let custom = "自定义 Example / 保留"
        LocalizationProbe.require(DesktopLabels.source(custom) == custom && ImportMessages.display(custom) == custom, "Custom source or import message changed")
        LocalizationProbe.require(HubCatalogLabels.message(custom) == custom, "Third-party message changed")
        for category in HubCategory.allCases { verify(category.title) }
        for perspective in Perspective.allCases {
            verify(perspective.name)
            verify(perspective.searchTitle)
            verify(perspective.emptyTitle)
            LocalizationProbe.require(DesktopLabels.source(perspective.storageName) == perspective.name, "Perspective storage name mismatch")
        }
        verify(String(localized: "自建资料库"))
        verify(String(localized: "等待 iCloud"))
        verify(String(localized: "PersonOS · 分析模型"))
        verify(String(localized: "同步状态"))
        LocalizationProbe.require(!CloudApp.catalog.isEmpty, "Missing cloud catalog")
        for app in CloudApp.catalog {
            if let preview = app.previewTitle { verify(preview) }
        }
        let disclosure = HubDisclosure(reads: "定期读取所选智能体的本机会话，也可手动导入对话文件",
                                       saves: "会话标题、双方发言正文、角色和时间", example: custom)
        guard let display = HubCatalogLabels.scope(disclosure, for: "agent-sessions") else {
            LocalizationProbe.fail("Missing disclosure")
        }
        verify(display.reads)
        verify(display.saves)
        LocalizationProbe.require(display.example == custom, "Sample text changed")
        LocalizationProbe.require(HubCatalogLabels.scope(disclosure, for: "third-party") == disclosure, "Third-party disclosure changed")
        let changed = HubDisclosure(reads: custom, saves: disclosure.saves, example: custom)
        LocalizationProbe.require(HubCatalogLabels.scope(changed, for: "agent-sessions") == changed, "Updated disclosure changed")

        checkSystemApps(english: english)
        checkGmail(english: english)

        // Rendering the pure walkthrough screen avoids WelcomeFilm's catalog startup task.
        _ = NSApplication.shared
        for separate in [false, true] {
            var story = WelcomeStory(separateInstall: separate)
            let expected: [WelcomeStory.Chapter] = separate
                ? [.opening, .capture, .timeline, .memory, .ready] : WelcomeStory.Chapter.allCases
            LocalizationProbe.require(story.chapters == expected, "Unexpected tour chapters")
            let prefix = separate ? "\(language)-separate" : language
            for (index, page) in expected.enumerated() {
                verify(page.title)
                verify(story.nextTitle(after: page))
                verify(story.caption(for: page))
                let frame = story.playback.frame(at: 20, reduce: true)
                LocalizationProbe.require(frame.current.page == page && frame.cursor(in: expected) == Double(index),
                                          "Incorrect tour destination or progress at \(page)")
                let screen = WelcomeScreen(story: .constant(story), frame: frame, perform: { _ in })
                    .frame(width: 832, height: 564).background(.white).environment(\.colorScheme, .light)
                let renderer = ImageRenderer(content: screen)
                guard let image = renderer.cgImage, image.width == 832, image.height == 564,
                      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { LocalizationProbe.fail("Cannot render \(page)") }
                do {
                    try png.write(to: directory.appendingPathComponent("\(prefix)-\(page).png"))
                } catch {
                    LocalizationProbe.fail("Could not save \(page): \(error)")
                }
                story.move(1)
            }
            for page in expected.reversed() {
                LocalizationProbe.require(story.chapter == page, "Incorrect reverse destination at \(page)")
                story.move(-1)
            }
            LocalizationProbe.require(story.chapter == .opening, "Moved before first chapter")
        }
        print("OK \(language): navigation, persisted names, grants, imports, errors, cloud and both walkthroughs")
    }

    private static func checkSystemApps(english: Bool) {
        let source = HubSource(id: "catalog", name: "PersonOS Hub", address: HubPublisherLinks.hub.absoluteString,
                               isDefault: true, issue: "")
        LocalizationProbe.require(PersonalHostSource.events.title == (english ? "Calendar" : "日历") &&
                                  PersonalHostSource.reminders.title == (english ? "Reminders" : "提醒事项"),
                                  "System source titles must match the app names")
        func displayed(_ marker: String, source: String = ImportFormat.taskFeed.title) -> String {
            let item = Capture(id: "record-test", kind: "file", url: "", title: "Example",
                               text: marker + "\nExample", source: source)
            return Event(item).displaySource
        }
        LocalizationProbe.require(displayed("[things]") == "Things" &&
                                  displayed("[apple-notes]") == (english ? "Notes" : "备忘录") &&
                                  displayed("[unknown]") == ImportFormat.taskFeed.displayTitle &&
                                  displayed("[things]", source: "Example") == "Example",
                                  "Imported records should display only recognized feed names")
        let names = ["apple-mail": english ? "Mail" : "邮件", "apple-contacts": english ? "Contacts" : "通讯录",
                     "apple-notes": english ? "Notes" : "备忘录",
                     "apple-planner": english ? "Calendar & Reminders" : "日历与提醒事项"]
        for (slug, name) in names {
            let path = URL(fileURLWithPath: "Hub/connectors/\(slug)/connector.json")
            guard let package = try? JSONDecoder().decode(HubPackage.self, from: Data(contentsOf: path)) else {
                LocalizationProbe.fail("Missing \(slug) fixture")
            }
            let item = HubEntry(id: "catalog/" + slug, package: package, source: source, installed: false,
                                bundled: package.runtime == nil, canInstall: package.runtime != nil,
                                updateAvailable: false, reason: "", digest: "test", isLocal: false,
                                installedDigest: nil, installedVersion: nil, installedExtensions: nil,
                                active: false, status: "", publisherUnknown: false)
            LocalizationProbe.require(item.displayName == name && item.cardName == name,
                                      "Unexpected system app name for \(slug): \(item.displayName)")
        }
    }

    private static func checkGmail(english: Bool) {
        let base = URL(fileURLWithPath: "Hub/connectors/gmail")
        let decoder = JSONDecoder()
        guard let package = try? decoder.decode(HubPackage.self, from: Data(contentsOf: base.appendingPathComponent("connector.json"))),
              let disclosure = try? decoder.decode(HubDisclosure.self, from: Data(contentsOf: base.appendingPathComponent("disclosure.json"))) else {
            LocalizationProbe.fail("Missing Gmail fixture")
        }
        let source = HubSource(id: "catalog", name: "PersonOS Hub", address: HubPublisherLinks.hub.absoluteString, isDefault: true, issue: "")
        let link = english ? "link to the original email" : "原邮件链接"
        let sender = english ? "sender" : "发件人"
        for version in ["0.2.0", package.version] {
            let item = HubEntry(id: "catalog/gmail", package: package, source: source, installed: true, bundled: false,
                                canInstall: false, updateAvailable: false, reason: "", digest: "test", isLocal: false,
                                installedDigest: "test", installedVersion: version, installedExtensions: nil,
                                active: false, status: "", disclosure: disclosure, publisherUnknown: false, unlisted: true)
            LocalizationProbe.require(item.displayDisclosure?.saves.contains(link) == true, "Gmail directory link missing")
            for include in [false, true] {
                guard let scope = item.selectedDisclosure(["mail"], includeSender: include) else {
                    LocalizationProbe.fail("Missing Gmail collection scope")
                }
                LocalizationProbe.verify(scope.saves, english: english)
                LocalizationProbe.require(scope.saves.localizedCaseInsensitiveContains(sender) == include,
                                          "Gmail sender choice not reflected")
                LocalizationProbe.require(scope.saves.contains(link) == (version != "0.2.0"),
                                          "Gmail link disclosure does not match the installed worker")
            }
        }
    }
}
