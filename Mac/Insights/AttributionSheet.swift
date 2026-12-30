import SwiftUI

/// No remote browsing or background edits. A new source snapshot drops the
/// entire selection, including any original currently presented for inspection.
@MainActor
struct AttributionSheet: View {
    @ObservedObject var owner: PersonModel
    @ObservedObject var model: TimeStories
    let open: (String) -> Void
    var showOwner = false
    @Environment(\.dismiss) private var dismiss

    private var local: Bool { owner.canPresent && !owner.localAccess.personalHost.remoteView }

    var body: some View {
        Group {
            if local, let stamp = model.stamp {
                AttributionReview(stamp: stamp, showOwner: showOwner) { query, offset, edit in
                    guard local, model.stamp == stamp else { throw AttributionIssue.changed }
                    let reply = try await StoryWorker.call("attribution", query: query, id: stamp,
                                                           offset: offset, attribution: edit)
                    guard local, model.stamp == stamp else { throw AttributionIssue.changed }
                    if reply.status == "conflict" { throw AttributionIssue.conflict }
                    if reply.status == "invalid" { throw AttributionIssue.invalid }
                    guard reply.status == "ready", reply.stamp == stamp, let page = reply.attribution else {
                        throw AttributionIssue.changed
                    }
                    if let edit { model.attributionChanged(edit) }
                    return page
                } original: { event in
                    Group {
                        if event.source.hasPrefix("contact:") {
                            ContactConversation(source: event.source, label: event.name, stamp: stamp)
                        } else {
                            let source = DecisionCitation(id: event.source, title: event.name, source: event.name,
                                                          at: event.at, offset: event.offset, original: event.original,
                                                          anchor: event.quote)
                            DecisionOriginal(citation: source, stamp: stamp) { id in
                                guard local, model.stamp == stamp else { return }
                                dismiss()
                                open(id)
                            }
                        }
                    }
                } refresh: {
                    model.refresh()
                }
                .id(stamp)
            } else {
                VStack(spacing: 16) {
                    if local && !model.failed {
                        ProgressView(AttributionText.value("正在核对本机资料")).controlSize(.small)
                    } else if local {
                        Button(AttributionText.value("重新读取")) { model.refresh() }
                    }
                    Button(AttributionText.value("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
                }.frame(width: 460, height: 240)
            }
        }
        .onAppear { if local { model.opened(owner) } else { dismiss() } }
        .onChange(of: local) { if !local { dismiss() } }
    }
}
