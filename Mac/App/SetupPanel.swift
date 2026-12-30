import AppKit
import SwiftUI

/// A child window follows the workspace across Spaces and minimizes with it.
@MainActor final class SetupPanel: NSPanel {
    static let size = CGSize(width: 832, height: 564)
    private weak var model: PersonModel?

    init(model: PersonModel, parent: NSWindow) {
        self.model = model
        let frame = NSRect(x: round(parent.frame.midX - Self.size.width / 2),
                           y: round(parent.frame.midY - Self.size.height / 2),
                           width: Self.size.width, height: Self.size.height)
        super.init(contentRect: frame, styleMask: [.borderless, .closable], backing: .buffered, defer: false)
        title = String(localized: "体验 PersonOS")
        isRestorable = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        isFloatingPanel = true
        hidesOnDeactivate = true
        collectionBehavior = [.fullScreenAuxiliary]
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        let host = NSHostingView(rootView: AgentSetupView(m: model, sync: model.agents)
            .environment(\.locale, .autoupdatingCurrent)
            .preferredColorScheme(.light)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous)))
        host.sizingOptions = []
        contentView = host
        parent.addChildWindow(self, ordered: .above)
        // AppKit resets a child to its parent’s level during attachment.
        level = .floating
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func performClose(_ sender: Any?) { model?.finishSetup() }
    override func cancelOperation(_ sender: Any?) { model?.finishSetup() }

    func dismiss() {
        parent?.removeChildWindow(self)
        orderOut(nil)
        contentView = nil
        model = nil
    }
}
