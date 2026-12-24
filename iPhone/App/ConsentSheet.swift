import SwiftUI

/// Common presentation only. Each source validates and submits its own one-time decision.
struct ConsentSheet<Details: View, Items: View>: View {
    @Environment(\.dismiss) private var dismiss
    let origin: String
    let symbol: String
    let caller: String
    let scope: String
    let purpose: String
    var remaining: Int?
    let current: Bool
    let busy: Bool
    let error: String?
    let summary: String
    var allowLabel = "允许一次"
    let canAllow: Bool
    let decline: () -> Void
    let allow: () -> Void
    @ViewBuilder let details: () -> Details
    @ViewBuilder let items: () -> Items

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(verbatim: origin).font(.subheadline.weight(.medium))
                Spacer(minLength: 4)
                if let remaining, current {
                    Text(verbatim: String(format: "%d:%02d", remaining / 60, remaining % 60))
                        .monospacedDigit().font(.subheadline)
                        .accessibilityLabel("剩余 \(remaining) 秒")
                }
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.callout.weight(.semibold))
                        .frame(width: 32, height: 32).background(.quaternary, in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("关闭").disabled(busy)
            }
            .foregroundStyle(.secondary)
            .padding(.leading, 22).padding(.trailing, 11).padding(.top, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: caller + " 想读取" + scope)
                            .font(.title.bold()).accessibilityAddTraits(.isHeader)
                        if !purpose.isEmpty {
                            Text(verbatim: purpose).font(.body).lineSpacing(3)
                        }
                        VStack(alignment: .leading, spacing: 5) { details() }
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if current {
                        items()
                    } else {
                        Label("申请已失效、已处理或连接已断开。", systemImage: "clock")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if !current, let error { Text(verbatim: error).font(.callout).foregroundStyle(.red) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.vertical, 18)
            }
            .scrollBounceBehavior(.basedOnSize)
            if current { actions }
        }
        .background(Color(uiColor: .systemBackground))
        .interactiveDismissDisabled(busy)
    }

    private var actions: some View {
        VStack(spacing: 6) {
            if let error {
                Text(verbatim: error).font(.footnote).foregroundStyle(.red).lineLimit(3)
                    .multilineTextAlignment(.center)
            }
            if busy {
                ProgressView().controlSize(.small)
            } else if !summary.isEmpty {
                Text(verbatim: summary).font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 56) {
                VStack(spacing: 5) {
                    Button(action: decline) {
                        Image(systemName: "hand.raised").font(.title3.weight(.medium))
                            .frame(width: 54, height: 54)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("拒绝")
                    Text("拒绝").font(.subheadline).accessibilityHidden(true)
                }
                VStack(spacing: 5) {
                    Button(action: allow) {
                        Image(systemName: "checkmark").font(.title3.weight(.semibold))
                            .foregroundStyle(Color(uiColor: .systemBackground))
                            .frame(width: 54, height: 54).background(Color.primary, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(allowLabel)
                    .disabled(!canAllow)
                    Text(verbatim: allowLabel).font(.subheadline).accessibilityHidden(true)
                }.opacity(canAllow ? 1 : 0.42)
            }.padding(.top, 6)
        }
        .disabled(busy)
        .padding(.horizontal, 22).padding(.top, 12).padding(.bottom, 4)
        .overlay(alignment: .top) { Divider() }
    }
}

struct ConsentList<Rows: View>: View {
    let disclosure: String
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("选择允许读取的内容").font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary).padding(.bottom, 10)
            rows()
            Divider()
            Text(verbatim: disclosure).font(.footnote)
                .foregroundStyle(.secondary).padding(.top, 14)
        }
    }
}

/// Inspecting the exact payload is independent of selecting a row for sharing.
struct ConsentItem<Payload: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let id: String
    let title: String
    let detail: String
    var preview = ""
    var locked = false
    let busy: Bool
    @Binding var selected: Set<String>
    @State private var expanded = false
    @ViewBuilder let payload: () -> Payload

    var body: some View {
        let checked = selected.contains(id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 0) {
                Button {
                    if !selected.insert(id).inserted { selected.remove(id) }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: locked ? "lock" : checked ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(checked ? Color.primary : Color.secondary.opacity(0.65))
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: title).font(.body.weight(.semibold))
                                .lineLimit(expanded ? nil : 2)
                            Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                            if !expanded && !preview.isEmpty {
                                Text(verbatim: preview).font(.subheadline).lineLimit(2).lineSpacing(2)
                                    .foregroundStyle(Color.primary.opacity(0.76)).transition(.identity)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .multilineTextAlignment(.leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(locked || busy)
                .accessibilityValue(locked ? "已锁定" : checked ? "已勾选" : "未勾选")
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { expanded.toggle() }
                } label: {
                    Image(systemName: "chevron.down").font(.footnote.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .foregroundStyle(.secondary).frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "收起发送内容" : "查看发送内容")
                .accessibilityHint(Text(verbatim: title))
            }.padding(.trailing, -10)
            if locked {
                Text("请先在云端访问管理中登记此设备。").font(.footnote).foregroundStyle(.secondary)
            }
            if expanded {
                payload().font(.subheadline).padding(12)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
                    .transition(.identity)
            }
        }
        .padding(.vertical, 16)
    }
}
