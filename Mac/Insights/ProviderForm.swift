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
      Text("添加模型供应商").font(.posTitle)
      Form {
        TextField("供应商", text: $name, prompt: Text("名称"))
        Picker("接口", selection: $api) {
          Text("OpenAI · Chat Completions").tag(PAModel.API.chat.rawValue)
          Text("OpenAI · Responses").tag(PAModel.API.responses.rawValue)
          Text("Anthropic · Messages").tag(PAModel.API.anthropic.rawValue)
          Text("Google · Gemini").tag(PAModel.API.google.rawValue)
        }
        TextField("服务地址", text: $base, prompt: Text("https://…")).help("输入基础地址，OpenCode 会补齐接口路径。")
        TextField("模型 ID", text: $model, prompt: Text("供应商提供的标识"))
        SecureField("API 密钥", text: $key, prompt: Text("无需密钥时留空")).help("密钥保存在本机钥匙串。")
      }.textFieldStyle(.roundedBorder)
      if !failure.isEmpty {
        Text(failure).font(.posMeta).foregroundStyle(POS.posTextDanger)
      }
      HStack {
        Spacer()
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(POSChoice())
        Button("添加并使用") {
          do {
            try pa.addProvider(name: name, base: base, api: api, key: key, model: model)
            dismiss()
          } catch { failure = error.localizedDescription }
        }.keyboardShortcut(.defaultAction).buttonStyle(POSChoice(primary: true))
      }
    }.padding(24).frame(width: 438)
  }
}
