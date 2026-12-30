import AppKit
import SwiftUI

// PersonOS Context Island's visual receipt. No policy or request data crosses this boundary.
private enum AgentIslandMotion {
    static let decisionAllowRing: TimeInterval = 0.40
    static let decisionAllowMarkDelay: TimeInterval = 0.28
    static let decisionAllowMark: TimeInterval = 0.26
    static let decisionAllowHold: TimeInterval = 0.54
    static let decisionDenyRing: TimeInterval = 0.28
    static let decisionDenyMarkDelay: TimeInterval = 0.28
    static let decisionDenyMark: TimeInterval = 0.18
    static let decisionDenyHold: TimeInterval = 0.38
    /// Mark fades out inside the stamp box before `BoringNotchSprings.close`.
    /// Opacity only, ease-out — long enough to read, short enough not to linger.
    static let decisionMarkHide: TimeInterval = 0.24
    static let decisionMarkHideAnimation = Animation.easeOut(duration: decisionMarkHide)
    /// Time until the mark starts hiding (draw + hold). Collapse waits for hide after this.
    static func decisionStampDuration(allowed: Bool) -> TimeInterval {
        if allowed {
            return decisionAllowMarkDelay + decisionAllowMark + decisionAllowHold
        }
        return decisionDenyMarkDelay + decisionDenyMark + decisionDenyHold
    }
}

enum IslandDecision: Equatable {
    case allowed
    case denied

    var isAllowed: Bool { self == .allowed }
}

struct IslandDecisionStamp: View {
    let decision: IslandDecision
    var onMarkLanded: () -> Void = {}
    var onFinished: () -> Void

    @State private var ringTrim: CGFloat = 0.20
    @State private var ringAngle: Double = -90
    @State private var markTrim: CGFloat = 0
    @State private var secondArmTrim: CGFloat = 0
    @State private var markScale: CGFloat = 0.72
    @State private var markAngle: Double = -16
    @State private var glow: CGFloat = 0
    @State private var ripple: CGFloat = 0.72
    @State private var rippleOpacity: CGFloat = 0
    @State private var appeared = false
    @State private var finished = false
    @State private var markLanded = false
    @State private var markOpacity: CGFloat = 1

    private var ink: Color {
        decision.isAllowed ? Color.white.opacity(0.75) : Color.white
    }

    var body: some View {
        ZStack {
            if decision.isAllowed {
                Circle()
                    .fill(ink.opacity(0.20 * glow))
                    .frame(width: 70, height: 70)
                    .blur(radius: 10)

                Circle()
                    .stroke(ink.opacity(0.55), lineWidth: 1.5)
                    .frame(width: 52, height: 52)
                    .scaleEffect(ripple)
                    .opacity(rippleOpacity)
            }

            Circle()
                .trim(from: 0, to: ringTrim)
                .stroke(ink, style: StrokeStyle(lineWidth: 2.75, lineCap: .round))
                .frame(width: 52, height: 52)
                .rotationEffect(.degrees(ringAngle))

            mark
                .frame(width: 28, height: 28)
                .scaleEffect(markScale)
                .rotationEffect(.degrees(markAngle))
        }
        .opacity(markOpacity)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(appeared ? 1 : 0)
        .scaleEffect(appeared ? 1 : 0.88)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(decision.isAllowed ? String(localized: "已允许") : String(localized: "已拒绝"))
        .onAppear { play() }
    }

    @ViewBuilder
    private var mark: some View {
        if decision.isAllowed {
            IslandCheckmarkShape()
                .trim(from: 0, to: markTrim)
                .stroke(ink, style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
        } else {
            ZStack {
                IslandCrossArm(rising: false)
                    .trim(from: 0, to: markTrim)
                    .stroke(ink, style: StrokeStyle(lineWidth: 3.4, lineCap: .round))
                IslandCrossArm(rising: true)
                    .trim(from: 0, to: secondArmTrim)
                    .stroke(ink, style: StrokeStyle(lineWidth: 3.4, lineCap: .round))
            }
        }
    }

    private func play() {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            appeared = true
            ringTrim = 1
            ringAngle = -90
            markTrim = 1
            secondArmTrim = 1
            markScale = 1
            markAngle = 0
            glow = decision.isAllowed ? 1 : 0
            landMark()
            scheduleFinish(after: 0.28)
            return
        }

        if decision.isAllowed {
            playAllowed()
        } else {
            playDenied()
        }
    }

    private func playAllowed() {
        withAnimation(.easeOut(duration: 0.16)) {
            appeared = true
        }
        withAnimation(.linear(duration: AgentIslandMotion.decisionAllowRing)) {
            ringAngle = 270
        }
        withAnimation(.easeOut(duration: AgentIslandMotion.decisionAllowRing)) {
            ringTrim = 1
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + AgentIslandMotion.decisionAllowMarkDelay) {
            landMark()
            withAnimation(.easeOut(duration: AgentIslandMotion.decisionAllowMark)) {
                markTrim = 1
                markAngle = 0
                glow = 1
            }
            withAnimation(.spring(response: 0.32, dampingFraction: 0.62)) {
                markScale = 1
            }
            ripple = 0.72
            rippleOpacity = 0.42
            withAnimation(.easeOut(duration: 0.46)) {
                ripple = 1.42
                rippleOpacity = 0
            }
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }

        scheduleFinish(after: AgentIslandMotion.decisionStampDuration(allowed: true))
    }

    private func playDenied() {
        markScale = 1
        markAngle = 0
        withAnimation(.easeOut(duration: 0.14)) {
            appeared = true
        }
        // 从顶点把弧画满，合上后再落叉。不转圈，免得像允许那一拍。
        withAnimation(.easeOut(duration: AgentIslandMotion.decisionDenyRing)) {
            ringTrim = 1
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + AgentIslandMotion.decisionDenyMarkDelay) {
            landMark()
            withAnimation(.easeOut(duration: AgentIslandMotion.decisionDenyMark)) {
                markTrim = 1
            }
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + AgentIslandMotion.decisionDenyMarkDelay + 0.10) {
            withAnimation(.easeOut(duration: 0.16)) {
                secondArmTrim = 1
            }
        }

        scheduleFinish(after: AgentIslandMotion.decisionStampDuration(allowed: false))
    }

    private func landMark() {
        guard !markLanded else { return }
        markLanded = true
        onMarkLanded()
    }

    private func scheduleFinish(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            hideMarkThenFinish()
        }
    }

    /// Ink leaves while the stamp box stays put. Collapse starts only after this fade ends.
    private func hideMarkThenFinish() {
        guard !finished else { return }
        finished = true
        let finish = onFinished
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            markOpacity = 0
            DispatchQueue.main.async(execute: finish)
            return
        }
        // Next turn so fade begin and collapse cannot share this run-loop.
        // Only `markOpacity` is in the animation — no trim, no island `withAnimation`.
        DispatchQueue.main.async {
            withAnimation(
                AgentIslandMotion.decisionMarkHideAnimation,
                completionCriteria: .logicallyComplete
            ) {
                markOpacity = 0
            } completion: {
                DispatchQueue.main.async(execute: finish)
            }
        }
    }
}

private struct IslandCheckmarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.width * 0.12, y: rect.height * 0.52))
        path.addLine(to: CGPoint(x: rect.width * 0.40, y: rect.height * 0.78))
        path.addLine(to: CGPoint(x: rect.width * 0.90, y: rect.height * 0.22))
        return path
    }
}

private struct IslandCrossArm: Shape {
    var rising: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let inset = rect.width * 0.12
        if rising {
            path.move(to: CGPoint(x: rect.width - inset, y: inset))
            path.addLine(to: CGPoint(x: inset, y: rect.height - inset))
        } else {
            path.move(to: CGPoint(x: inset, y: inset))
            path.addLine(to: CGPoint(x: rect.width - inset, y: rect.height - inset))
        }
        return path
    }
}
