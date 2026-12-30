import SwiftUI

struct PersonalHostSourceGrants: View {
    let device: PersonalHostPeer
    let apply: (Set<PersonalHostSource>) -> Void

    var body: some View {
        let enabled = device.acceptedSources ?? []
        DisclosureGroup(String(localized: "允许接收 · \(enabled.count.formatted()) 个来源")) {
            ForEach(PersonalHostSource.allCases, id: \.self) { source in
                Toggle(source.title, isOn: Binding(get: { enabled.contains(source) }, set: { on in
                    var next = enabled
                    if on { next.insert(source) } else { next.remove(source) }
                    apply(next)
                }))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(String(localized: "接收的原件进入本机资料库，沿用本机的浏览与共享权限。关闭不会移除已接收的资料。"))
                .foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
        }.font(.posControl).padding(.bottom, 8)
    }
}

struct PersonalHostSourceSettings: View {
    @ObservedObject var client: PersonalHostClient
    @Binding var scopes: [PersonalHostSource: PersonalHostSourceScope]

    var body: some View {
        Text(String(localized: "同步本机原件")).font(.posSection)
        Text(String(localized: "先在主机的已配对设备中允许接收。仅新增从应用设置时开始，包含之后导入的旧资料。手记含附件，实况照片含视频，已选原件的后续编辑也会发送。"))
            .font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
        POSFormGroup {
            ForEach(PersonalHostSource.allCases.prefix(5), id: \.self) { row($0) }
        }
        DisclosureGroup(String(localized: "其他导入和本机记录")) {
            POSFormGroup {
                ForEach(PersonalHostSource.allCases.dropFirst(5), id: \.self) { row($0) }
            }
        }.font(.posControl)
        Text(String(localized: "仅存本机的手记和已隐藏的照片不会发送。关闭或在本机删除只会停止后续同步。主机上的副本需在主机删除。"))
            .font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ source: PersonalHostSource) -> some View {
        let scope = scopes[source] ?? .off
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(source.title).font(.posControl)
                Spacer()
                if let state = client.sourceStatus[source], state.scope == scope, let count = state.pending {
                    Text(String(localized: "\(count.formatted()) 份待同步")).font(.posMeta).foregroundStyle(Color.hint)
                }
                Picker(source.title, selection: Binding(get: { scope }, set: { value in
                    scopes[source] = value == .off ? nil : value
                })) {
                    ForEach(PersonalHostSourceScope.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden().frame(width: 130)
            }
            if let state = client.sourceStatus[source], state.scope == scope, !state.issue.isEmpty {
                Text(state.issue).font(.posMeta).foregroundStyle(POS.posTextWarning)
            }
        }.padding(.vertical, 8)
    }
}
