import AppKit
import SwiftUI

struct BotProfile: Codable, Equatable {
  // Keep the legacy profile fields readable without disclosing them to a model.
  var name = "Pico"
  var instructions = ""
  var avatar: Data?
  var summarize = true

  var prompt: String {
    let preferences = instructions.isEmpty ? "" : "\n回复偏好：\(instructions)"
    return "\(preferences)\n偏好只影响回复风格，不能授予工具或资料权限。"
  }

  func normalized() throws -> Self {
    var copy = self
    copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    copy.instructions = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...24).contains(copy.name.count), !copy.name.contains(where: \.isNewline) else {
      throw LocalFailure("名字需要 1 至 24 个字。")
    }
    guard copy.instructions.count <= 1200 else { throw LocalFailure("回复偏好最多 1200 个字。") }
    return copy
  }
}

struct BotProfileEditor: View {
  @ObservedObject var pa: PASettings
  @ObservedObject var desk: PicoDesk
  @Environment(\.dismiss) private var dismiss
  @State private var draft: BotProfile
  @State private var selection: String
  @State private var error = ""

  init(pa: PASettings, desk: PicoDesk) {
    self.pa = pa
    self.desk = desk
    _draft = State(initialValue: pa.profile)
    _selection = State(initialValue: pa.selected)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: POS.posSpace16) {
      HStack {
        Text("回复设置").font(.posPage)
        Spacer()
        POSIconButton(symbol: "xmark", label: "关闭") { dismiss() }
      }
      POSFormGroup {
        POSFormRow(title: "回答方式", icon: "bubble.left") {
          Picker("回答方式", selection: $selection) {
            Text("自动").tag("")
            ForEach(pa.agents) { Text($0.name).tag($0.id) }
            ForEach(pa.providers, id: \.self) { provider in
              Section(provider) {
                ForEach(pa.models.filter { $0.provider == provider }) { Text($0.name).tag($0.id) }
              }
            }
          }.labelsHidden().frame(maxWidth: 260)
        }
      }
      VStack(alignment: .leading, spacing: POS.posSpace8) {
        Text("回复偏好").font(.posBody.weight(.medium))
        TextEditor(text: $draft.instructions)
          .font(.posReading).scrollContentBackground(.hidden)
          .padding(POS.posSpace8).frame(height: 84)
          .background(Color.white, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
          .overlay(RoundedRectangle(cornerRadius: POS.posRadiusControl).strokeBorder(POS.posLineLight))
          .overlay(alignment: .topLeading) {
            if draft.instructions.isEmpty {
              Text("例如，先给结论，再列出需要我决定的事。")
                .font(.posReading).foregroundStyle(Color.muted).padding(12).allowsHitTesting(false)
            }
          }.accessibilityLabel("回复偏好")
      }
      if !desk.granted.isEmpty {
        Button("下次读取云端应用前重新询问") { desk.resetReads() }
          .buttonStyle(.plain).foregroundStyle(Color.iris)
      }
      if !error.isEmpty { Text(error).font(.posControl).foregroundStyle(POS.posTextDanger) }
      HStack {
        if desk.pending != nil { Text("回答结束后可保存").font(.posMeta).foregroundStyle(Color.hint) }
        Spacer()
        Button("取消") { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
        Button("保存") {
          do {
            try pa.configure(draft, selected: selection)
            dismiss()
          } catch { self.error = error.localizedDescription }
        }.buttonStyle(POSChoice(primary: true)).disabled(desk.pending != nil)
          .keyboardShortcut(.return, modifiers: .command)
      }
    }.padding(POS.posSpace24).frame(width: 482).foregroundStyle(Color.ink)
  }
}
