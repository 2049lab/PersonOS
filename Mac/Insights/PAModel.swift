import CryptoKit
import Foundation

/// Same provider/model identity and overrides as ThinkShaper's model-config.mjs.
/// Credential fields never appear in picker values or user defaults.
struct PAModel: Identifiable, Sendable {
  enum API: String, Decodable {
    case anthropic = "anthropic-messages"
    case google = "google-generative-ai"
    case chat = "openai-completions"
    case responses = "openai-responses"
    case codex = "codex-subscription"
  }

  let provider: String
  let providerName: String
  let model: String
  let name: String
  let api: API
  let base: URL
  let contextWindow: Int
  let maxInputTokens: Int?
  let limit: Int
  let maxField: String
  fileprivate let key: String
  fileprivate let headers: [String: String]
  var id: String { provider + "/" + model }

  static func validSessionName(_ value: String) -> Bool {
    value.range(of: #"\A[A-Za-z0-9_.-]{1,96}\z"#, options: .regularExpression) != nil &&
      value != "." && value != ".."
  }

  // Only the checked local subscription probe can add this route. It has no
  // API key, HTTP endpoint or representation in the general provider catalog.
  static func sessionCodex(_ model: String) -> PAModel? {
    guard validSessionName(model), let base = URL(string: "codex://chatgpt") else { return nil }
    return PAModel(provider: "personos-codex", providerName: "Codex · ChatGPT", model: model,
                   name: model, api: .codex, base: base, contextWindow: 0, maxInputTokens: nil,
                   limit: 0, maxField: "", key: "", headers: [:])
  }

  // The session reader uses a strict Chat Completions envelope. Never drop
  // custom headers or silently adapt another protocol for unattended work.
  var sessionEndpoint: URL? {
    if api == .codex { return base }
    guard api == .chat, base.scheme == "https", headers.isEmpty, maxField == "max_tokens",
          Self.validSessionName(model)
    else { return nil }
    return base.path.hasSuffix("/chat/completions") ? base : base.appendingPathComponent("chat/completions")
  }

  var sessionCompatible: Bool { api == .codex || (sessionEndpoint != nil && sessionKey != nil) }

  func usesLiteralKey(_ value: String) -> Bool { !key.hasPrefix("$") && key == value }

  var sessionKey: String? {
    guard let secret = try? credential(key), !secret.isEmpty, secret.utf8.count <= 4096,
          secret.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
    return secret
  }

  // Keep saved folder plans scoped to the model and endpoint that created them.
  var historyID: String {
    let route = [id, api.rawValue, base.absoluteString].joined(separator: "\n")
    return Data(SHA256.hash(data: Data(route.utf8))).base64EncodedString()
  }

  private struct Configuration: Decodable {
    struct Defaults: Decodable {
      let defaultProvider: String?
      let defaultModel: String?
    }
    struct Provider: Decodable {
      let name, baseUrl, apiKey: String?
      let api: API?
      let headers: [String: String]?
      let models: [Model]
    }
    struct Model: Decodable {
      struct Compat: Decodable { let maxTokensField: String? }
      let id: String
      let name, baseUrl, apiKey: String?
      let api: API?
      let contextWindow, maxTokens, maxInputTokens: Int?
      let headers: [String: String]?
      let compat: Compat?
    }
    let providers: [String: Provider]
    let thinkshaperDefaults: Defaults?
  }

  static func catalog(_ data: Data) throws -> [PAModel] {
    let invalid = LocalFailure("无法导入模型配置。请检查模型 ID、接口格式和 HTTPS 地址。本机服务可使用 HTTP。")
    guard let config = try? JSONDecoder().decode(Configuration.self, from: data) else {
      throw invalid
    }
    var result: [PAModel] = []
    var ids = Set<String>()
    let pref = config.thinkshaperDefaults
    for provider in config.providers.keys.sorted() {
      guard let p = config.providers[provider], !provider.isEmpty else { throw invalid }
      for row in p.models {
        guard !row.id.isEmpty, !row.id.contains(where: \.isNewline),
          !row.id.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
            ["", ".", ".."].contains($0)
          }),
          let api = row.api ?? p.api, api != .codex, let raw = row.baseUrl ?? p.baseUrl,
          let base = URL(string: raw), api != .google || !row.id.contains("/"),
          let host = base.host, !host.isEmpty,
          base.query == nil, base.fragment == nil, base.user == nil, base.password == nil,
          base.scheme == "https"
            || (base.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host))
        else { throw invalid }
        let flash = ["deepseek-v4.1-flash-1017", "deepseek-v4.1-flash-1214", "deepseek-v4.1-flash"]
          .contains(row.id.lowercased())
        let entry = PAModel(
          provider: provider, providerName: p.name ?? provider, model: row.id,
          name: row.name ?? row.id, api: api, base: base,
          contextWindow: max(1, row.contextWindow ?? (flash ? 262_144 : 65_536)),
          maxInputTokens: row.maxInputTokens, limit: max(1, row.maxTokens ?? (flash ? 32_768 : 4096)),
          maxField: row.compat?.maxTokensField == "max_completion_tokens"
            ? "max_completion_tokens" : "max_tokens",
          key: row.apiKey.flatMap { $0.isEmpty ? nil : $0 } ?? p.apiKey ?? "",
          headers: (p.headers ?? [:]).merging(row.headers ?? [:]) { _, new in new })
        guard ids.insert(entry.id).inserted else { throw invalid }
        result.append(entry)
      }
    }
    guard !result.isEmpty else { throw invalid }
    if let idx = result.firstIndex(where: {
      $0.provider == pref?.defaultProvider && $0.model == pref?.defaultModel
    }) {
      result.insert(result.remove(at: idx), at: 0)
    }
    return result
  }

  private func credential(_ value: String) throws -> String {
    guard value.hasPrefix("$") else { return value }
    let key = String(value.dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
    guard let resolved = ProcessInfo.processInfo.environment[key], !resolved.isEmpty else {
      throw LocalFailure("找不到模型所需的环境变量。请检查供应商配置。")
    }
    return resolved
  }

  func openCodeModel() throws -> [String: Any] {
    var fields = [String: String]()
    for (key, value) in headers {
      let label = key.lowercased()
      guard
        !["host", "content-length", "transfer-encoding", "connection", "cookie"].contains(label),
        !key.contains(where: \.isNewline)
      else { throw LocalFailure("模型请求头不可用。") }
      fields[label] = try credential(value)
    }
    let secret = try credential(key)
    switch api {
    case .codex:
      throw LocalFailure("Codex 仅用于单独授权的会话整理。")
    case .anthropic:
      fields["anthropic-version"] = "2023-06-01"
      if !secret.isEmpty { fields["x-api-key"] = secret }
    case .google:
      if !secret.isEmpty { fields["x-goog-api-key"] = secret }
    case .chat, .responses:
      if !secret.isEmpty { fields["authorization"] = "Bearer " + secret }
    }
    fields["content-type"] = "application/json"
    guard !fields.values.contains(where: { $0.contains(where: \.isNewline) }) else {
      throw LocalFailure("模型凭据格式错误。")
    }
    return [
      "input": min(max(1, maxInputTokens ?? contextWindow), contextWindow),
      "id": model, "api": api.rawValue,
      "base": base.absoluteString.hasSuffix("/")
        ? String(base.absoluteString.dropLast()) : base.absoluteString,
      "context": contextWindow, "limit": min(limit, max(1, contextWindow / 2)),
      "headers": fields, "maxField": maxField,
    ]
  }
}
