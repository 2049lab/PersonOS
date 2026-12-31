#if os(macOS)
import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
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

/// Each displayed selection owns one system control, one policy evaluation and
/// one context. A late reply from a detached view can never approve a new scope.
@MainActor final class ApprovalFingerprint: ObservableObject {
    let context = LAContext()
    let view: LAAuthenticationView
    private var cancelled = false

    init() {
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        view = LAAuthenticationView(context: context, controlSize: .small)
    }

    var isVisible: Bool {
        !cancelled && !Task.isCancelled && view.window?.isVisible == true &&
            !view.isHiddenOrHasHiddenAncestor && !view.visibleRect.isEmpty
    }

    func cancel() {
        cancelled = true
        context.invalidate()
    }
}

struct ApprovalTouchID: View {
    let title: String
    let authenticate: @MainActor (ApprovalFingerprint) async throws -> Void
    @State private var failed = false

    var body: some View {
        HStack(spacing: 10) {
            if failed {
                Button(String(localized: "重试触控 ID")) { failed = false }
                    .accessibilityIdentifier("approval-retry")
            } else {
                Text(verbatim: title)
                Text(String(localized: "触控 ID")).fontWeight(.semibold)
                LiveSensor(authenticate: authenticate, failed: $failed)
            }
        }
        .font(.system(size: 15))
        .accessibilityElement(children: .contain)
        .accessibilityHint(String(localized: "使用触控 ID 验证"))
    }

    private struct Sensor: NSViewRepresentable {
        let fingerprint: ApprovalFingerprint

        func makeNSView(context: Context) -> LAAuthenticationView { fingerprint.view }
        func updateNSView(_ view: LAAuthenticationView, context: Context) {}
    }

    private struct LiveSensor: View {
        let authenticate: @MainActor (ApprovalFingerprint) async throws -> Void
        @Binding var failed: Bool
        @StateObject private var fingerprint = ApprovalFingerprint()

        var body: some View {
            Sensor(fingerprint: fingerprint)
                .fixedSize()
                .accessibilityIdentifier("approval-touch-id")
                .onDisappear { fingerprint.cancel() }
                .task { @MainActor in
                    // SwiftUI measures the panel before AppKit brings it onscreen.
                    // Never start a system-wide Touch ID prompt while unattached.
                    do {
                        for _ in 0..<60 where !fingerprint.isVisible {
                            try await Task.sleep(for: .milliseconds(16))
                        }
                        guard fingerprint.isVisible else { throw CancellationError() }
                        try await authenticate(fingerprint)
                    } catch {
                        if !Task.isCancelled { failed = true }
                    }
                }
        }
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
