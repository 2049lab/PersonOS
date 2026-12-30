import SwiftUI

struct PersonalHostClipSettings: View {
    @ObservedObject var personalHost: PersonalHostGateway
    let peer: PersonalHostPeer
    @Binding var scope: PersonalHostClipScope?

    var body: some View {
        POSFormGroup {
            POSFormRow(title: String(localized: "浏览器手动剪藏"), icon: "bookmark") {
                Picker(String(localized: "浏览器手动剪藏"), selection: $scope) {
                    Text(String(localized: "关")).tag(PersonalHostClipScope?.none)
                    Text(String(localized: "仅新增")).tag(PersonalHostClipScope?.some(.new))
                    Text(String(localized: "包含历史")).tag(PersonalHostClipScope?.some(.all))
                }.labelsHidden().frame(width: 146)
            }
        }
        if scope != nil {
            Text(String(localized: "发送手动保存的网页、网址、批注和附件，不含自动采集。删除本机剪藏时会请求撤回主机上未编辑的副本。关闭同步保留已送达的副本。"))
                .font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
        }
        if scope != peer.clipScope {
            Text(String(localized: "应用后生效")).font(.posMeta).foregroundStyle(Color.hint)
        } else if let scope {
            if let result = personalHost.clipStatus[peer.id], result.scope == scope {
                if let confirmed = result.confirmed, let pending = result.pending {
                    Text(String(localized: "主机已确认 \(confirmed.formatted()) 条 · 待同步 \(pending.formatted()) 条")).font(.posMeta).foregroundStyle(Color.hint)
                }
                if let issue = result.issue {
                    Text(issue.message).font(.posControl).foregroundStyle(POS.posTextWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(String(localized: "等待扫描剪藏")).font(.posMeta).foregroundStyle(Color.hint)
            }
        }
    }
}

extension PersonalHostClipSync {
    // An initial scan can span many worker pages. Keep it off the UI actor.
    static func preparing(_ scope: PersonalHostClipScope?, for peer: PersonalHostPeer) async throws -> PersonalHostPeer {
        var updated = peer
        try configure(scope, peer: &updated, root: desktop)
        return updated
    }
}
