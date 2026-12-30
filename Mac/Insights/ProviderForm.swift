import SwiftUI

struct ProviderForm: View {
  @ObservedObject var pa: PASettings
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var base = ""
  @State private var api = PAModel.API.chat.rawValue
  @State private var key = ""
  @State private var model = ""
  @State private var failure = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(String(localized: "添加模型供应商")).font(.posTitle)
      Form {
        TextField(String(localized: "供应商"), text: $name, prompt: Text(String(localized: "名称")))
        Picker(String(localized: "接口"), selection: $api) {
          Text("OpenAI · Chat Completions").tag(PAModel.API.chat.rawValue)
          Text("OpenAI · Responses").tag(PAModel.API.responses.rawValue)
          Text("Anthropic · Messages").tag(PAModel.API.anthropic.rawValue)
          Text("Google · Gemini").tag(PAModel.API.google.rawValue)
        }
        TextField(String(localized: "服务地址"), text: $base, prompt: Text("https://…")).help(String(localized: "输入基础地址，OpenCode 会补齐接口路径。"))
        TextField(String(localized: "模型 ID"), text: $model, prompt: Text(String(localized: "供应商提供的标识")))
        SecureField(String(localized: "API 密钥"), text: $key, prompt: Text(String(localized: "无需密钥时留空"))).help(String(localized: "密钥保存在本机钥匙串。"))
      }.textFieldStyle(.roundedBorder)
      if !failure.isEmpty {
        Text(failure).font(.posMeta).foregroundStyle(POS.posTextDanger)
      }
      HStack {
        Spacer()
        Button(String(localized: "取消")) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(POSChoice())
        Button(String(localized: "添加并使用")) {
          do {
            try pa.addProvider(name: name, base: base, api: api, key: key, model: model)
            dismiss()
          } catch { failure = error.localizedDescription }
        }.keyboardShortcut(.defaultAction).buttonStyle(POSChoice(primary: true))
      }
    }.padding(24).frame(width: 438)
  }
}
