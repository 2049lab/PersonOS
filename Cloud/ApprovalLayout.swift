#if os(macOS)
import AppKit
import SwiftUI

/// Keep the controls visible while long lists and expanded excerpts scroll.
struct ApprovalLayout<Header: View, Body: View, Footer: View>: View {
    let maximumHeight: CGFloat
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Body
    @ViewBuilder let footer: () -> Footer
    @State private var headerHeight: CGFloat = 165
    @State private var contentHeight: CGFloat = 64
    @State private var footerHeight: CGFloat = 34

    var body: some View {
        VStack(spacing: 16) {
            header().fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { headerHeight = $0 }
            ScrollView {
                content().frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(contentHeight, max(64, maximumHeight - headerHeight - footerHeight - 80)))
            .background(.background.opacity(0.72), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.06)))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            footer().fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { footerHeight = $0 }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(ApprovalSurface())
        .privacySensitive()
    }
}

struct ApprovalSurface: View {
    var body: some View {
        Color(nsColor: .windowBackgroundColor).overlay(.primary.opacity(0.055))
    }
}

struct ApprovalAction: View {
    @Environment(\.isEnabled) private var enabled
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(verbatim: title).fontWeight(.semibold)
                Image(systemName: "touchid").font(.system(size: 23, weight: .light))
                    .foregroundStyle(enabled ? Color.pink : Color.secondary)
            }
        }
        .accessibilityIdentifier("approval-allow")
        .accessibilityHint(String(localized: "使用触控 ID 验证"))
    }
}

/// Only a verified launcher may supply a product icon. A claimed client name is never proof.
struct ApprovalHeading: View {
    var signedApplication: String?
    var launcherIcon: NSImage?
    var credential = false
    var symbol = "person.crop.circle"
    var caption: String
    var name: String?
    var identityLabel: String?
    private static let productIcon = Bundle.main.url(forResource: "PersonOS", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) }
    private var verified: Bool { signedApplication != nil || credential }

    var body: some View {
        VStack(spacing: 13) {
            Text(String(localized: "PersonOS 请求授权"))
                .font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
            HStack(spacing: 0) {
                if let launcherIcon, signedApplication != nil {
                    Image(nsImage: launcherIcon).resizable().scaledToFit()
                        .frame(width: 64, height: 64)
                } else {
                    Image(systemName: credential ? "key.fill" : symbol)
                        .font(.system(size: 27, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 52, height: 52)
                        .background(.background, in: RoundedRectangle(cornerRadius: 13))
                        .frame(width: 64, height: 64)
                }
                ZStack {
                    Rectangle().fill(.primary.opacity(0.13)).frame(height: 2)
                    Image(systemName: verified ? "checkmark.circle.fill" : "lock.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, verified ? Color.green : Color.secondary)
                        .font(.system(size: 17, weight: .semibold))
                }.frame(width: 86).padding(.horizontal, -6)
                if let logo = Self.productIcon {
                    Image(nsImage: logo).resizable().scaledToFit().frame(width: 64, height: 64)
                } else {
                    Image(systemName: "lock.shield.fill").font(.system(size: 43)).frame(width: 64, height: 64)
                }
            }.accessibilityHidden(true)
            VStack(spacing: 4) {
                HStack(spacing: 5) {
                    if let name {
                        Text(verbatim: name).fontWeight(.semibold)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Text(verbatim: caption).layoutPriority(1).lineLimit(2)
                }
                .font(.system(size: 16)).multilineTextAlignment(.center)
                if let identityLabel {
                    HStack(spacing: 4) {
                        if !verified {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        Text(verbatim: identityLabel).foregroundStyle(verified ? Color.secondary : Color.primary)
                    }.font(.system(size: 12, weight: .medium))
                }
            }
        }.frame(maxWidth: .infinity)
    }
}
#endif
