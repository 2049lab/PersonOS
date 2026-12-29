import SwiftUI

enum PhoneTab: Int, CaseIterable, Identifiable {
    case timeline, memory, approvals
    var id: Self { self }
    var title: String {
        switch self {
        case .timeline: "记录"
        case .memory: "记忆"
        case .approvals: "审计与授权"
        }
    }
    var icon: String {
        switch self {
        case .timeline: "house"
        case .memory: "square.stack.3d.up"
        case .approvals: "checkmark.shield"
        }
    }
}

/// Keep navigation and pending actions scoped to a single unlocked workspace.
@Observable @MainActor
final class PhoneNavigation {
    enum Sheet: String, Identifiable {
        case settings, health, tags, editor, attachment
        var id: String { rawValue }
    }

    enum Intent: Equatable {
        case write, search(String)
    }

    var tab = PhoneTab.timeline
    var sheet: Sheet?
    var intent: Intent?
    var composing = false
    var savedEntry = 0
    var timelineID = UUID()

    func select(_ destination: PhoneTab) {
        if destination != .timeline { composing = false }
        tab = destination
    }

    func open(_ action: Intent) {
        select(.timeline)
        intent = action
    }

    func present(_ sheet: Sheet) {
        self.sheet = sheet
    }
}

struct PhoneRail: View {
    @Environment(PhoneNavigation.self) private var navigation
    @Environment(PhoneSession.self) private var session
    @EnvironmentObject private var cloud: PersonCloud

    var body: some View {
        HStack(spacing: 10) {
            ForEach(PhoneTab.allCases) { tab in
                let selected = navigation.tab == tab
                let count = tab == .approvals ? session.requests.count + cloud.requests.count : 0
                Button {
                    navigation.select(tab)
                } label: {
                    Image(systemName: tab.icon)
                        .symbolVariant(selected ? .fill : .none)
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(selected ? Color.primary.opacity(0.095) : .clear, in: Capsule())
                        .overlay(alignment: .topTrailing) {
                            if count > 0 {
                                Text(count > 99 ? "99+" : String(count))
                                    .font(.caption2.weight(.semibold)).foregroundStyle(.white)
                                    .padding(.horizontal, 4).frame(minWidth: 17, minHeight: 17)
                                    .background(.red, in: Capsule())
                            }
                        }
                        .frame(height: 46).contentShape(Rectangle())
                }
                .accessibilityLabel(tab.title)
                .accessibilityValue(count > 0 ? "\(count) 条待处理" : "")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("rail.\(tab)")
            }
        }
        .frame(maxWidth: 238)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .buttonStyle(.plain)
        .background {
            LinearGradient(colors: [.clear, .phoneCanvas, .phoneCanvas], startPoint: .top, endPoint: .bottom)
                .padding(.top, -22).ignoresSafeArea(edges: .bottom)
        }
    }
}
