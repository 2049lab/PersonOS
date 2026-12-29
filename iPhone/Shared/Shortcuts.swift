import SwiftUI

/// Widgets can open a screen. Parameters or external URLs must never submit a decision.
enum Shortcut: String, Identifiable {
    case timeline, record, approvals, health
    var id: String { rawValue }
    var url: URL { URL(string: "personos://\(rawValue)")! }

    init?(url: URL) {
        guard let host = url.host(), let route = Self(rawValue: host), route.url == url else { return nil }
        self = route
    }
}

struct PersonMark: View {
    var monochrome = false

    var body: some View {
        Image("PersonMark")
            .renderingMode(monochrome ? .template : .original)
            .resizable()
            .aspectRatio(1, contentMode: .fit)
            .accessibilityHidden(true)
    }
}
