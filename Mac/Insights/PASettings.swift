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
  var label = "PersonOS · 分析模型"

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
  @Published private(set) var models: [PAModel] = []
  @Published private(set) var selected = ""
  @Published private(set) var shareExcerpts = false
  @Published private(set) var failure: String?
  @Published private(set) var checks: [String: String] = [:]
  @Published private(set) var checking = false
  @Published private(set) var loaded = false
  private let defaults: UserDefaults
  private let vault: any PAConfigurationStore & Sendable
  private let availableAgents: [PicoAgent]?
  private var loading: Task<Void, Never>?
  var onCatalogChanged: (() -> Void)?
  @Published private(set) var revision = UUID()
  @Published private(set) var agents: [PicoAgent] = []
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

  var active: PAModel? { models.first { $0.id == selected } }

  // This is the initial value in the consent picker, never a background grant.
  // Codex is intentionally absent from HTTP model menus and provider exports.
  var sessionPreferredID: String { defaults.string(forKey: "pa.session.preferred") ?? "" }
  private var codexModels: [PAModel] {
    (defaults.stringArray(forKey: "pa.session.codex") ?? []).compactMap(PAModel.sessionCodex)
  }
  var sessionModels: [PAModel] { models + codexModels }

  func preferSessionCodex(_ model: PAModel) {
    guard model.api == .codex else { return }
    // Preserve any previously bound model when the account default changes.
    var names = codexModels.map(\.model)
    if !names.contains(model.model) { names.append(model.model) }
    defaults.set(names, forKey: "pa.session.codex")
    defaults.set(model.id, forKey: "pa.session.preferred")
    revision = UUID()
  }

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

  init(defaults: UserDefaults = .standard, vault: (any PAConfigurationStore & Sendable)? = nil,
       availableAgents: [PicoAgent]? = nil) {
    self.defaults = defaults
    let scope =
      ProcessInfo.processInfo.environment["PERSONOS_HOME"] ?? Bundle.main.bundleIdentifier
      ?? "local"
    self.vault = vault ?? PAKeychain(account: scope)
    self.availableAgents = availableAgents
  }

  // The shell provides this object on every page. Only model consumers need CLI discovery and Keychain.
  func loadIfNeeded() async {
    guard !loaded else { return }
    if let loading { return await loading.value }
    let task = Task { [vault, availableAgents] in
      let (found, catalog) = await Task.detached(priority: .userInitiated) {
        let found = (availableAgents ?? PicoAgent.discover()).filter { $0.kind == .codex }
        let catalog = Result { try vault.read().map(PAModel.catalog) ?? [] }
        return (found, catalog)
      }.value
      agents = found
      do { models = try catalog.get() } catch { failure = error.localizedDescription }
      // Access can be revoked while the Keychain is responding.
      let saved = defaults.string(forKey: "pa.model") ?? ""
      selected = models.contains { $0.id == saved } || agents.contains { $0.id == saved } ? saved : defaultID
      shareExcerpts = !saved.isEmpty && saved == selected && active != nil && defaults.bool(forKey: "pa.excerpts")
      loaded = true
      loading = nil
    }
    loading = task
    await task.value
  }

  /// Re-read the Keychain for each background pass without discovering agents
  /// or falling back to credentials cached by the settings panel.
  func sessionModel(id: String) async -> PAModel? {
    guard !id.isEmpty, !Task.isCancelled else { return nil }
    if let codex = codexModels.first(where: { $0.id == id }) { return codex }
    let model = await Task.detached(priority: .utility) { [vault] () -> PAModel? in
      guard let data = try? vault.read(), let catalog = try? PAModel.catalog(data) else { return nil }
      return catalog.first { $0.id == id && $0.sessionCompatible }
    }.value
    return Task.isCancelled ? nil : model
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
    shareExcerpts = enabled && active != nil
    if shareExcerpts { defaults.set(selected, forKey: "pa.model") }
    defaults.set(shareExcerpts, forKey: "pa.excerpts")
    revision = UUID()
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
      onCatalogChanged?()
    } catch { failure = error.localizedDescription }
  }

  func addProvider(name: String, base: String, api: String, key: String, model: String,
                   forSessions: Bool = false) throws {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let base = base.trimmingCharacters(in: .whitespacesAndNewlines)
    let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !model.isEmpty, !base.isEmpty else {
      throw LocalFailure("请填写供应商、服务地址和模型 ID。")
    }
    typealias Object = [String: Any]
    var config = Object()
    if let data = try vault.read() {
      guard let old = try JSONSerialization.jsonObject(with: data) as? Object, old["providers"] is Object else {
        throw LocalFailure("无法读取已保存的配置。")
      }
      if forSessions {
        let catalog = try PAModel.catalog(data)
        if let existing = catalog.first(where: {
          $0.providerName == name && $0.model == model && $0.base.absoluteString == base &&
            $0.sessionCompatible && $0.usesLiteralKey(key)
        }) {
          models = catalog
          defaults.set(existing.id, forKey: "pa.session.preferred")
          revision = UUID()
          return
        }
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
    let choice = id + "/" + model
    if forSessions && !next.contains(where: { $0.id == choice && $0.sessionCompatible }) {
      throw LocalFailure("模型不支持会话整理。")
    }
    try vault.replace(data)
    models = next
    if forSessions {
      defaults.set(choice, forKey: "pa.session.preferred")
      revision = UUID()
      if !hasSelection { choose(choice) }
    } else { choose(choice) }
    checks = [:]
    failure = nil
    // Adding a new, unbound model does not replace the active session route.
    if !forSessions { onCatalogChanged?() }
  }

  func remove() {
    do {
      try vault.remove()
      models = []
      defaults.removeObject(forKey: "pa.session.preferred")
      defaults.removeObject(forKey: "pa.session.codex")
      if agent == nil { choose("") }
      checks = [:]
      failure = nil
      onCatalogChanged?()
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
        _ = try await PicoHarness.activity(model, instructions: "Connection test.", prompt: "Reply only OK.")
        checks[model.id] = "已连接"
      } catch { checks[model.id] = error.localizedDescription }
    }
  }
}

struct PAConfigurationView: View {
  let openSessions: () -> Void
  @EnvironmentObject private var pa: PASettings
  @State private var confirmingRemove = false
  @State private var confirmingTest = false
  @State private var confirmingImport = false
  @State private var adding = false
  @State private var importURL: URL?

  var body: some View {
    Group {
      if pa.loaded { configuration }
      else { ProgressView("正在读取模型配置").controlSize(.small) }
    }.task { await pa.loadIfNeeded() }
  }

  private var configuration: some View {
    VStack(alignment: .leading, spacing: POS.posSpace20) {
      HStack(spacing: POS.posSpace12) {
        VStack(alignment: .leading, spacing: 3) {
          Text("分析模型").font(.posSection)
          Text(pa.title).font(.posControl).lineLimit(1).truncationMode(.middle).foregroundStyle(Color.hint)
        }
        Spacer()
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
      POSFormGroup {
        POSNavigationRow(title: "会话整理", icon: "text.bubble", value: "单独选择模型并授权", action: openSessions)
      }
      if pa.active != nil {
        POSFormGroup {
          POSFormRow(title: "允许整理文件夹时发送所选资料摘录", icon: "doc.text") {
            Toggle("允许整理文件夹时发送所选资料摘录", isOn: Binding(get: { pa.shareExcerpts }, set: { pa.setExcerpts($0) }))
              .labelsHidden().toggleStyle(.switch).controlSize(.small)
          }.help("仅用于「整理文件夹」。更换模型后自动关闭。")
        }
      }
      POSFormGroup {
        POSFormRow(title: "本机 Agent · 仅用于洞察", icon: "terminal") {
          Button("重新查找") { pa.refreshAgents() }.buttonStyle(POSChoice())
        }
        ForEach(pa.agents) { agent in
          choice(agent.id, agent.name, detail: "使用本机登录")
            .help("所选 Agent 使用自己的账号、工具、历史和联网设置。")
        }
        if pa.agents.isEmpty {
          Text("未发现 Codex").font(.posBody).foregroundStyle(Color.muted).frame(height: POS.posSizeRow)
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
          + "在本机钥匙串保存模型配置，更新同一标识的供应商并保留其余配置。仅在使用相应分析功能时调用。")
    }
    .alert("移除 PersonOS 的模型配置？", isPresented: $confirmingRemove) {
      Button("取消", role: .cancel) {}
      Button("移除", role: .destructive) { pa.remove() }
    } message: {
      Text("移除全部供应商和密钥副本。保留本机 Agent、外部原配置和已保存的资料。")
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
