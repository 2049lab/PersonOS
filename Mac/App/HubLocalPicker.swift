import AppKit
import SwiftUI

struct LocalPickerOption: Decodable, Identifiable, Sendable {
    let id, name: String
}

/// Selection is a separate, metadata-only Apple event. Task and note contents are
/// read by the pinned worker only after the user confirms a specific scope.
enum LocalPickerSource: String, Sendable {
    case things
    case notes = "apple-notes"

    enum Failure: Error { case missing, denied, unavailable, timedOut }

    var title: String {
        switch self {
        case .things: String(localized: "选择 Things 项目")
        case .notes: String(localized: "选择备忘录文件夹")
        }
    }

    private var bundleID: String {
        switch self {
        case .things: "com.culturedcode.ThingsMac"
        case .notes: "com.apple.Notes"
        }
    }

    var script: String {
        let selection: String
        switch self {
        case .things:
            selection = """
            const app = Application("com.culturedcode.ThingsMac");
            return app.projects().map(project => {
                const id = project.id();
                const name = project.name();
                if (project.id() !== id) throw Error();
                return {id, name};
            });
            """
        case .notes:
            // Match the worker's private-folder check up to the owning account.
            selection = """
            const app = Application("com.apple.Notes");
            const accounts = new Map(app.accounts().map(a => [a.id(), a.name()]));
            const items = [];
            for (const folder of app.folders()) {
                const id = folder.id(), path = [];
                let current = folder;
                for (let depth = 0; depth < 32; depth++) {
                    if (current.shared() !== false) break;
                    path.unshift(current.name());
                    current = current.container();
                    const owner = current.id();
                    if (accounts.has(owner)) {
                        if (folder.id() !== id) throw Error();
                        path.unshift(accounts.get(owner));
                        items.push({id, name: path.join(" / ")});
                        break;
                    }
                }
            }
            return items;
            """
        }
        return """
        function choices() {
          \(selection)
        }
        function run() {
          try { return JSON.stringify({items: choices()}); }
          catch (e) { return JSON.stringify({error: Number(e.errorNumber) || -1}); }
        }
        """
    }

    func decode(_ data: Data) throws -> [LocalPickerOption] {
        struct Reply: Decodable { let items: [LocalPickerOption]?; let error: Int? }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        if reply.error == -1743 { throw Failure.denied }
        guard reply.error == nil, let items = reply.items else { throw Failure.unavailable }
        var ids = Set<String>()
        for item in items {
            let valid: Bool
            switch self {
            case .things:
                valid = item.id.wholeMatch(of: #/[A-Za-z0-9_-]{8,128}/#) != nil
            case .notes:
                valid = item.id.hasPrefix("x-coredata://") && item.id.utf8.count <= 512 &&
                    URL(string: item.id)?.host?.isEmpty == false &&
                    item.id.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
            }
            guard valid, ids.insert(item.id).inserted,
                  !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.unavailable }
        }
        return items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func load() async throws -> [LocalPickerOption] {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil else { throw Failure.missing }
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = output
        let fd = output.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.unavailable }
        try Task.checkCancellation()
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.timedOut }
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                guard data.count + count <= 2_097_152 else { throw Failure.unavailable }
                data.append(contentsOf: buffer.prefix(count))
            } else if count == 0 && !process.isRunning {
                guard process.terminationStatus == 0 else { throw Failure.unavailable }
                return try decode(data)
            } else if count == 0 || errno == EAGAIN || errno == EINTR {
                try await Task.sleep(for: .milliseconds(60))
            } else {
                throw Failure.unavailable
            }
        }
    }
}

struct HubLocalPicker: View {
    let source: LocalPickerSource
    @Binding var selection: String
    @State private var attempt = 0
    @State private var phase = Phase.loading
    @State private var filter = ""

    private enum Phase {
        case loading, loaded([LocalPickerOption]), failed(LocalPickerSource.Failure)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(source.title).fontWeight(.medium)
                Spacer()
                if case .loading = phase {
                    ProgressView().controlSize(.small)
                } else {
                    Button(String(localized: "重新载入")) {
                        selection = ""
                        filter = ""
                        phase = .loading
                        attempt += 1
                    }.buttonStyle(.link)
                }
            }
            switch phase {
            case .loading:
                Text(String(localized: "正在读取列表。若系统询问，请允许 PersonOS 控制该应用。"))
            case .loaded(let choices):
                if choices.isEmpty {
                    Text(source == .things
                         ? String(localized: "没有找到项目。请在 Things 中新建一个项目，再重新载入。")
                         : String(localized: "没有找到可用的私人文件夹。请在备忘录中检查后重新载入。"))
                } else {
                    options(choices)
                }
            case .failed(let failure):
                Text(message(failure))
                if failure == .denied,
                   let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                    Link(String(localized: "打开自动化设置"), destination: url)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task(id: attempt) {
            do {
                let choices = try await source.load()
                try Task.checkCancellation()
                phase = .loaded(choices)
            } catch {
                if !Task.isCancelled { phase = .failed(error as? LocalPickerSource.Failure ?? .unavailable) }
            }
        }
    }

    @ViewBuilder private func options(_ choices: [LocalPickerOption]) -> some View {
        let visible = choices.filter { filter.isEmpty || $0.name.localizedStandardContains(filter) }
        if choices.count > 6 {
            TextField(String(localized: "按名称搜索"), text: $filter).textFieldStyle(.roundedBorder)
                .onChange(of: filter) { _, _ in
                    if !visible.contains(where: { $0.id == selection }) { selection = "" }
                }
        }
        if visible.isEmpty {
            Text(String(localized: "没有匹配的名称")).foregroundStyle(.secondary)
        } else {
            // Stable identifiers never appear in labels, logs or the search field.
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visible) { choice in
                        Button { selection = choice.id } label: {
                            HStack(spacing: 8) {
                                Image(systemName: selection == choice.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selection == choice.id ? Color.accentColor : Color.secondary)
                                Text(verbatim: choice.name).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                            }.padding(.horizontal, 10).frame(height: 34).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help(choice.name)
                        .accessibilityAddTraits(selection == choice.id ? .isSelected : [])
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: CGFloat(min(visible.count, 5) * 34))
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
        }
    }

    private func message(_ error: LocalPickerSource.Failure) -> String {
        switch error {
        case .missing: source == .things ? String(localized: "这台 Mac 上没有找到 Things 3。") : String(localized: "这台 Mac 上没有找到备忘录。")
        case .denied: String(localized: "请在「隐私与安全性 → 自动化」中允许 PersonOS 访问该应用，然后重新载入。")
        case .timedOut: String(localized: "读取列表超时，请确认应用已打开后重新载入。")
        case .unavailable: String(localized: "未能读取列表。请打开应用并检查自动化权限，然后重新载入。")
        }
    }
}

/// Bear's local reader accepts one literal tag, including nested tags.
enum LocalBearTag {
    static func valid(_ input: String) -> Bool {
        let tag = input.hasPrefix("#") ? String(input.dropFirst()) : input
        return tag.unicodeScalars.count <= 128 && tag.utf8.count <= 511 &&
            !tag.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) } &&
            tag.wholeMatch(of: #/[\p{L}\p{N}_][\p{L}\p{N}_-]*(?:/[\p{L}\p{N}_-]+)*/#) != nil
    }
}
