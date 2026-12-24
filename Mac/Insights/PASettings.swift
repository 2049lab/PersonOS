import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers

protocol PAConfigurationStore {
  func read() throws -> Data?
  func replace(_ data: Data) throws
  func remove() throws
}

/// Store the complete snapshot together. A failed import must never pair one
/// provider's credential with a different revision's endpoint.
struct PAKeychain: PAConfigurationStore {
  let account: String
  var service = "com.personos.local.pa.models"
  var label = "PersonOS · 模型与回复"

  private var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecAttrSynchronizable as String: false,
    ]
  }

  private func check(_ status: OSStatus) throws {
    guard status == errSecSuccess else {
      throw LocalFailure("无法访问钥匙串，请检查这台 Mac 的钥匙串权限（\(status)）。")
    }
  }

  func read() throws -> Data? {
    var request = query
    request[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    try check(status)
    guard let packed = item as? NSData else { throw LocalFailure("无法读取钥匙串内容。") }
    return try packed.decompressed(using: .lzfse) as Data
  }

  func replace(_ data: Data) throws {
    let packed = try (data as NSData).compressed(using: .lzfse)
    let update = [kSecValueData as String: packed]
    var entry = query
    entry[kSecAttrLabel as String] = label
    entry[kSecValueData as String] = packed
    let status = SecItemAdd(entry as CFDictionary, nil)
    if status == errSecDuplicateItem {
      try check(SecItemUpdate(query as CFDictionary, update as CFDictionary))
    } else {
      try check(status)
    }
  }

  func remove() throws {
    let status = SecItemDelete(query as CFDictionary)
    if status != errSecItemNotFound { try check(status) }
  }
}

@MainActor
final class PASettings: ObservableObject {
  private let profileFile = POInsightFile<BotProfile>("Assistant.json", empty: BotProfile())
  @Published private(set) var profile = BotProfile()
  @Published private(set) var models: [PAModel] = []
  @Published private(set) var selected = ""
  @Published private(set) var shareExcerpts = false
  @Published private(set) var failure: String?
  @Published private(set) var checks: [String: String] = [:]
  @Published private(set) var checking = false
  private let defaults: UserDefaults
  private let vault: any PAConfigurationStore
  @Published private(set) var revision = UUID()
  @Published private(set) var agents: [PicoAgent] = []
  private(set) var epoch: UUID
  var agent: PicoAgent? { agents.first { $0.id == selected } }
  var hasSelection: Bool { active != nil || agent != nil }
  var title: String { active?.name ?? agent?.name ?? "暂无可用模型" }

  // A saved choice wins. The imported catalog already puts its default model first.
  private var defaultID: String {
    models.first?.id ?? agents.first(where: { $0.kind == .codex })?.id ?? ""
  }

  func refreshAgents() {
    let old = agent
    agents = PicoAgent.discover()
    if let old, agent?.historyID != old.historyID { setExcerpts(false) }
    if selected.isEmpty { selected = defaultID }
  }

  func resetContext() {
    Self.discardSession(epoch)
    epoch = UUID()
    defaults.set(epoch.uuidString, forKey: "pa.epoch")
    revision = UUID()
  }

  static func discardSession(_ id: UUID) {
    let expired = PicoHarness.folder(id)
    Task.detached(priority: .utility) {
      do { try FileManager.default.removeItem(at: expired) } catch let error as CocoaError
        where error.code == .fileNoSuchFile
      { return } catch { NSLog("Pico session cleanup failed (%d)", (error as NSError).code) }
    }
  }

  var active: PAModel? { models.first { $0.id == selected } }
  var providers: [String] {
    models.map(\.provider).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
  }
  var source: URL {
    let env = ProcessInfo.processInfo.environment
    let dir =
      env["THINKSHAPER_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Application Support/ThinkShaper")
    return dir.appendingPathComponent("models.json")
  }

  init(defaults: UserDefaults = .standard, vault: (any PAConfigurationStore)? = nil,
       availableAgents: [PicoAgent] = PicoAgent.discover()) {
    self.defaults = defaults
    profile = profileFile.value
    epoch = defaults.string(forKey: "pa.epoch").flatMap(UUID.init(uuidString:)) ?? UUID()
    defaults.set(epoch.uuidString, forKey: "pa.epoch")
    let scope =
      ProcessInfo.processInfo.environment["PERSONOS_HOME"] ?? Bundle.main.bundleIdentifier
      ?? "local"
    self.vault = vault ?? PAKeychain(account: scope)
    agents = availableAgents
    do {
      if let data = try self.vault.read() { models = try PAModel.catalog(data) }
    } catch { failure = error.localizedDescription }
    let saved = defaults.string(forKey: "pa.model") ?? ""
    selected = saved.isEmpty ? defaultID : saved
    shareExcerpts = !saved.isEmpty && hasSelection && defaults.bool(forKey: "pa.excerpts")
  }

  func configure(_ draft: BotProfile, selected id: String) throws {
    let updated = try draft.normalized()
    guard id.isEmpty || models.contains(where: { $0.id == id }) || agents.contains(where: { $0.id == id }) else {
      throw LocalFailure("请选择可用的回答方式。")
    }
    guard profileFile.save(updated) else { throw LocalFailure(profileFile.issue ?? "未能保存回复设置") }
    let changed = profile.prompt != updated.prompt
    let summaryChanged = profile.summarize != updated.summarize
    profile = updated
    let previous = epoch
    choose(id)
    if changed && previous == epoch { resetContext() }
    if summaryChanged && previous == epoch { revision = UUID() }
  }

  func choose(_ id: String) {
    guard
      id.isEmpty || models.contains(where: { $0.id == id })
        || agents.contains(where: { $0.id == id })
    else { return }
    let resolved = id.isEmpty ? defaultID : id
    defaults.set(id, forKey: "pa.model")
    guard resolved != selected else { return }
    setExcerpts(false)
    selected = resolved
  }

  func setExcerpts(_ enabled: Bool) {
    shareExcerpts = enabled && hasSelection
    if shareExcerpts { defaults.set(selected, forKey: "pa.model") }
    defaults.set(shareExcerpts, forKey: "pa.excerpts")
    resetContext()
  }

  func importCatalog(from url: URL?) {
    do {
      typealias Object = [String: Any]
      let data: Data
      if let url {
        guard url.isFileURL, let bytes = try? Data(contentsOf: url), bytes.count < 1_000_000 else {
          throw LocalFailure("未能读取 models.json，请检查模型配置。")
        }
        data = bytes
      } else {
        data = try OpenCodeCatalog.load()
      }
      let imported = try PAModel.catalog(data)
      guard var config = try JSONSerialization.jsonObject(with: data) as? Object,
        var incoming = config["providers"] as? Object
      else { throw LocalFailure("模型配置不完整。") }
      if let saved = try vault.read() {
        guard let old = try JSONSerialization.jsonObject(with: saved) as? Object,
          let providers = old["providers"] as? Object
        else { throw LocalFailure("无法读取原配置。") }
        for (id, provider) in providers where incoming[id] == nil { incoming[id] = provider }
      }
      config["providers"] = incoming
      let merged = try JSONSerialization.data(withJSONObject: config)
      let catalog = try PAModel.catalog(merged)
      try vault.replace(merged)
      let keep = defaults.string(forKey: "pa.model")?.isEmpty == false &&
        (agent != nil || catalog.contains { $0.id == selected })
      models = catalog
      if keep { setExcerpts(false) } else { choose(imported[0].id) }
      checks = [:]
      failure = nil
    } catch { failure = error.localizedDescription }
  }

  func addProvider(name: String, base: String, api: String, key: String, model: String) throws {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let base = base.trimmingCharacters(in: .whitespacesAndNewlines)
    let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !model.isEmpty, !base.isEmpty else {
      throw LocalFailure("请填写供应商、服务地址和模型 ID。")
    }
    typealias Object = [String: Any]
    var config = Object()
    if let data = try vault.read() {
      guard let old = try JSONSerialization.jsonObject(with: data) as? Object else {
        throw LocalFailure("无法读取已保存的配置。")
      }
      config = old
    }
    var providers = config["providers"] as? Object ?? [:]
    let id = "custom-" + UUID().uuidString
    providers[id] =
      ["name": name, "baseUrl": base, "api": api, "apiKey": key, "models": [["id": model]]]
      as Object
    config["providers"] = providers
    let data = try JSONSerialization.data(withJSONObject: config)
    let next = try PAModel.catalog(data)
    try vault.replace(data)
    models = next
    choose(id + "/" + model)
    checks = [:]
    failure = nil
  }

  func remove() {
    do {
      try vault.remove()
      models = []
      if agent == nil { choose("") }
      checks = [:]
      failure = nil
    } catch { failure = error.localizedDescription }
  }

  func verify() async {
    guard !checking else { return }
    checking = true
    checks = [:]
    defer { checking = false }
    // Each probe owns a real OpenCode process. Keep memory use bounded on large catalogs.
    for model in models {
      guard !Task.isCancelled else { break }
      do {
        _ = try await PicoHarness.respond(
          via: .provider(model), question: "Reply only OK.", excerpts: "", previous: [],
          epoch: UUID(), temporary: true, progress: { _, _ in })
        checks[model.id] = "已连接"
      } catch { checks[model.id] = error.localizedDescription }
    }
  }
}

struct PAConfigurationView: View {
  let desk: PicoDesk
  @State private var editingReply = false
  @EnvironmentObject private var pa: PASettings
  @State private var confirmingRemove = false
  @State private var confirmingTest = false
  @State private var confirmingImport = false
  @State private var adding = false
  @State private var importURL: URL?

  var body: some View {
    VStack(alignment: .leading, spacing: POS.posSpace20) {
      HStack(spacing: POS.posSpace12) {
        VStack(alignment: .leading, spacing: 3) {
          Text("模型与回复").font(.posSection)
          Text(pa.title).font(.posControl).lineLimit(1).truncationMode(.middle).foregroundStyle(Color.hint)
        }
        Spacer()
        Button("回复偏好") { editingReply = true }.buttonStyle(POSChoice())
        Menu("添加模型") {
          Button("添加供应商…") { adding = true }
          Button("从 OpenCode 导入…") {
            importURL = nil
            confirmingImport = true
          }
          Button("从 ThinkShaper 导入…") {
            importURL = pa.source
            confirmingImport = true
          }
          Button("导入 models.json…") {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.json]
            panel.allowsMultipleSelection = false
            if panel.runModal() == .OK, let url = panel.url {
              importURL = url
              confirmingImport = true
            }
          }
        }.menuStyle(.button).buttonStyle(POSChoice(primary: true)).fixedSize().disabled(pa.checking)
      }
      if let error = pa.failure { Text(error).foregroundStyle(POS.posTextDanger).font(.posMeta) }
      if pa.active != nil {
        POSFormGroup {
          POSFormRow(title: "允许整理文件夹时发送所选资料摘录", icon: "doc.text") {
            Toggle("允许整理文件夹时发送所选资料摘录", isOn: Binding(get: { pa.shareExcerpts }, set: { pa.setExcerpts($0) }))
              .labelsHidden().toggleStyle(.switch).controlSize(.small)
          }.help("仅用于「整理文件夹」。更换模型后自动关闭。")
        }
      }
      POSFormGroup {
        POSFormRow(title: "本机 Agent", icon: "terminal") {
          Button("重新查找") { pa.refreshAgents() }.buttonStyle(POSChoice())
        }
        ForEach(pa.agents) { agent in
          choice(agent.id, agent.name, detail: "使用本机登录")
            .help("所选 Agent 使用自己的账号、工具、历史和联网设置。")
        }
        if pa.agents.isEmpty {
          Text("未发现本机 Agent").font(.posBody).foregroundStyle(Color.muted).frame(height: POS.posSizeRow)
        }
      }
      ForEach(pa.providers, id: \.self) { provider in
        let items = pa.models.filter { $0.provider == provider }
        POSFormGroup {
          POSFormRow(title: items.first?.providerName ?? provider, icon: "server.rack") {
            Text("OpenCode · \(items.count) 个模型").font(.posMeta).foregroundStyle(Color.hint)
          }
          ForEach(items) { model in
            choice(model.id, model.name, detail: model.api.rawValue)
          }
        }
      }
      if !pa.models.isEmpty {
        HStack {
          Button(pa.checking ? "正在测试…" : "测试全部连接") { confirmingTest = true }
          Spacer()
          Button("移除配置") { confirmingRemove = true }
        }.buttonStyle(POSChoice()).disabled(pa.checking)
      }
    }
    .sheet(isPresented: $editingReply) { BotProfileEditor(pa: pa, desk: desk) }
    .sheet(isPresented: $adding) { ProviderForm(pa: pa) }
    .alert("向所有模型发送测试短句？", isPresented: $confirmingTest) {
      Button("取消", role: .cancel) {}
      Button("测试") { Task { await pa.verify() } }
    } message: {
      Text("模型服务商可能会收取费用。")
    }
    .alert("导入模型配置？", isPresented: $confirmingImport) {
      Button("取消", role: .cancel) {}
      Button("导入") { pa.importCatalog(from: importURL) }
    } message: {
      Text(
        (importURL == nil ? "读取本机 opencode.json 和 auth.json 中对应的 API 密钥，不导入登录会话与插件。" : "")
          + "在本机钥匙串保存模型配置，更新同一标识的供应商并保留其余配置。新消息会发给选中的服务。")
    }
    .alert("移除 PersonOS 的模型配置？", isPresented: $confirmingRemove) {
      Button("取消", role: .cancel) {}
      Button("移除", role: .destructive) { pa.remove() }
    } message: {
      Text("移除全部供应商和密钥副本。保留本机 Agent、外部原配置和聊天记录。")
    }
  }

  private func choice(_ id: String, _ name: String, detail: String) -> some View {
    let selected = id == pa.selected
    let check = pa.checks[id]
    return Button {
      pa.choose(id)
    } label: {
      HStack(spacing: POS.posSpace12) {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
          .font(.posTitle).frame(width: POS.posSpace20)
          .foregroundStyle(selected ? Color.iris : Color.muted)
        Text(name).font(.posControl).lineLimit(1)
        Spacer(minLength: 2)
        if pa.checking && id.contains("/") && check == nil {
          ProgressView().controlSize(.small)
        } else {
          Text(check ?? detail).font(.posMeta).lineLimit(1).truncationMode(.middle)
            .foregroundStyle(
              check == nil ? Color.hint : (check == "已连接" ? POS.posTextSuccess : POS.posTextDanger)
            )
            .help(check ?? detail)
        }
      }.frame(height: POS.posSizeRow)
        .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityValue(selected ? "已选中" : "未选中")
  }
}
