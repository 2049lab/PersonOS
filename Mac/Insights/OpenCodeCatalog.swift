import Foundation

/// Import only supported model definitions and the matching API keys. Host
/// plugins, instructions, MCP servers, account sessions and OAuth stay outside.
enum OpenCodeCatalog {
  private typealias Object = [String: Any]
  private static let adapters = [
    "@ai-sdk/openai-compatible": "openai-completions",
    "@ai-sdk/openai": "openai-responses",
    "@ai-sdk/anthropic": "anthropic-messages",
    "@ai-sdk/google": "google-generative-ai",
  ]

  static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> Data {
    let env = ProcessInfo.processInfo.environment
    let config =
      env["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
      ?? home.appendingPathComponent(".config")
    let data =
      env["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) }
      ?? home.appendingPathComponent(".local/share")
    let auth = data.appendingPathComponent("opencode/auth.json")
    let file = config.appendingPathComponent("opencode/opencode.json")
    guard FileManager.default.fileExists(atPath: file.path) else {
      throw LocalFailure(String(localized: "未找到本机 OpenCode 的 opencode.json。"))
    }
    return try convert(
      Data(contentsOf: file),
      auth: FileManager.default.fileExists(atPath: auth.path) ? Data(contentsOf: auth) : nil)
  }

  static func convert(_ config: Data, auth: Data?) throws -> Data {
    let invalid = LocalFailure(String(localized: "未找到支持的 OpenCode 模型。需要 JSON 配置、明确的服务地址和模型 ID。"))
    guard let raw = try JSONSerialization.jsonObject(with: config) as? Object,
      let source = raw["provider"] as? [String: Object]
    else { throw invalid }
    let keys =
      try auth.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Object] } ?? [:]
    let disabled = Set(raw["disabled_providers"] as? [String] ?? [])
    let enabled = raw["enabled_providers"] as? [String]
    var providers = Object()
    var defaults = Object()
    for (id, provider) in source where !disabled.contains(id) && enabled?.contains(id) != false {
      guard let npm = provider["npm"] as? String, let api = adapters[npm],
        let options = provider["options"] as? Object, var base = options["baseURL"] as? String,
        let models = provider["models"] as? [String: Object], !models.isEmpty
      else { continue }
      if api == "anthropic-messages" {
        if base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/v1") { base.removeLast(3) }
      }
      let explicitKey = options["apiKey"] as? String
      let authEntry = keys[id]
      if explicitKey == nil, let authEntry, authEntry["type"] as? String != "api" { continue }
      var key = explicitKey ?? (authEntry?["key"] as? String) ?? ""
      if key.hasPrefix("{env:"), key.hasSuffix("}") { key = "$" + key.dropFirst(5).dropLast() }
      if key.hasPrefix("{file:") { continue }
      let localID = "opencode:" + id
      let entries = models.keys.sorted().map { model -> Object in
        let definition = models[model] ?? [:]
        let limit = definition["limit"] as? Object
        var row: Object = ["id": model, "name": definition["name"] as? String ?? model]
        row["contextWindow"] = limit?["context"]
        row["maxInputTokens"] = limit?["input"]
        row["maxTokens"] = limit?["output"]
        row["headers"] = definition["headers"] as? [String: String]
        return row
      }
      providers[localID] =
        [
          "name": provider["name"] as? String ?? id, "baseUrl": base, "api": api,
          "apiKey": key, "headers": options["headers"] as? [String: String] ?? [:],
          "models": entries,
        ] as Object
      if let model = models.keys.first(where: { id + "/" + $0 == raw["model"] as? String }) {
        defaults = ["defaultProvider": localID, "defaultModel": model]
      }
    }
    guard !providers.isEmpty else { throw invalid }
    return try JSONSerialization.data(withJSONObject: [
      "providers": providers, "thinkshaperDefaults": defaults,
    ])
  }
}
