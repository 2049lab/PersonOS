import SwiftUI
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

struct LockScreen: View {
    @ObservedObject var lock: AppLock
    @ObservedObject var access: LocalAccess
    @AppStorage(AgentSetupStage.preference) private var completedSetup = false
    @AppStorage("personos.welcome.en") private var english = !(Locale.preferredLanguages.first ?? "zh").hasPrefix("zh")
    @State private var settingsError = ""
    @State private var options: (touchID: Bool, system: Bool)?
    @State private var retry = 0

    var body: some View {
        let system = lock.method == .system
        let ready = system || lock.touchID == .ready
        let setup = lock.requiresSetup || (!system && (!completedSetup || (lock.touchID != nil && !ready)))
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Mark(size: 24)
                PersonWord()
                Spacer()
            }.padding(.horizontal, 26).padding(.top, 36)
            Spacer()
            VStack(spacing: 0) {
                if setup {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 29, weight: .medium))
                        .foregroundStyle(Color.iris)
                        .frame(width: 72, height: 72)
                        .background(POS.posSurfaceWash, in: Circle())
                        .accessibilityHidden(true)
                } else {
                    VaultIcon()
                }
                Text(setup ? text("保护你的个人资料", "Protect your library") : text("PersonOS 已锁定", "PersonOS is locked"))
                    .font(.posPage).padding(.top, 20)
                Text(instruction)
                    .font(.posReading).foregroundStyle(Color.hint).padding(.top, 9)
                if access.waitingCount > 0 {
                    HStack(spacing: 12) {
                        Label(text("有 \(access.waitingCount) 个本机读取申请，解锁后逐条确认",
                                   "Unlock to review local requests (\(access.waitingCount))."), systemImage: "checkmark.shield")
                            .font(.posControl)
                        Spacer()
                        Button(access.waitingCount == 1 ? text("拒绝", "Deny") : text("全部拒绝", "Deny all")) { access.declineWaiting() }
                            .buttonStyle(POSChoice())
                    }.padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color.soft, in: RoundedRectangle(cornerRadius: 12)).padding(.top, 14)
                }
                if let state = lock.touchID, setup && !lock.requiresSetup {
                    touchIDRow(state).posPaper().padding(.top, 28)
                }
                if lock.busy {
                    ProgressView().controlSize(.small)
                        .frame(height: 40).padding(.top, 28)
                } else if lock.requiresSetup {
                    firstUseActions
                } else if ready || lock.touchID == nil {
                    Button { lock.unlock(using: lock.method, english: english) } label: {
                        Label(system ? text("使用 macOS 验证", "Verify with macOS") : text("使用触控 ID 解锁", "Unlock with Touch ID"),
                              systemImage: system ? "lock.open" : "touchid")
                            .frame(minWidth: 145, minHeight: 40)
                    }.buttonStyle(POSChoice(primary: true))
                        .keyboardShortcut(.defaultAction).padding(.top, 28)
                } else {
                    Button {
                        settingsError = ""
                        lock.unlock(using: lock.method, english: english)
                    } label: {
                        Label(text("重新检查", "Check again"), systemImage: "arrow.clockwise")
                    }.buttonStyle(POSChoice())
                        .keyboardShortcut(.defaultAction).padding(.top, 24)
                }
                let message = settingsError.isEmpty || ready ? lock.message : settingsError
                Text(message.isEmpty ? hint : message)
                    .font(.posControl).foregroundStyle(message.isEmpty ? Color.muted : POS.posTextWarning)
                    .padding(.top, 16)
            }.frame(width: 510)
                .opacity(lock.phase == .verifying ? 0 : 1)
                .allowsHitTesting(lock.phase != .verifying)
                .accessibilityHidden(lock.phase == .verifying)
            Spacer()
            Color.clear.frame(height: 60)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { POSBackdrop() }
        .foregroundStyle(Color.ink).tint(Color.iris)
        .preferredColorScheme(.light).ignoresSafeArea(.container, edges: .top)
        .task(id: retry) {
            guard lock.requiresSetup else { return }
            let available = await lock.availableMethods()
            if !Task.isCancelled { options = available }
        }
    }

    private func text(_ zh: String, _ en: String) -> String { english ? en : zh }

    // A menu item or deep link can open the native lock window before the tour.
    // Require the same explicit selection and live verification in that case.
    @ViewBuilder private var firstUseActions: some View {
        if let options {
            VStack(spacing: 12) {
                if options.touchID {
                    Button { lock.unlock(using: .touchID, english: english) } label: {
                        Label(text("使用触控 ID", "Use Touch ID"), systemImage: "touchid")
                    }.buttonStyle(POSChoice(primary: true))
                }
                if options.system {
                    Button { lock.unlock(using: .system, english: english) } label: {
                        Label(text("使用 macOS 系统验证", "Use macOS authentication"), systemImage: "lock.open")
                    }.buttonStyle(POSChoice(primary: !options.touchID))
                }
                if !options.touchID || !options.system {
                    Button(text("重新检查", "Check again")) { retry += 1 }.buttonStyle(POSChoice())
                }
            }.padding(.top, 24)
        } else {
            ProgressView().controlSize(.small).padding(.top, 24)
        }
    }

    private var hint: String {
        if lock.requiresSetup || lock.method == .system {
            return text("身份由 macOS 验证，可使用 Mac 登录密码。PersonOS 不会读取或保存密码。",
                        "macOS can verify you with your login password. PersonOS never sees or stores it.")
        }
        if !completedSetup {
            return text("指纹由 macOS 验证，PersonOS 不会读取或保存指纹。", "macOS verifies your fingerprint. PersonOS never sees or stores it.")
        }
        return text("Mac 闲置、锁屏或休眠时自动锁定。", "PersonOS locks when your Mac is idle, locked or asleep.")
    }

    private var instruction: String {
        if lock.phase == .checking { return text("正在检查安全设置…", "Checking security settings…") }
        if lock.phase == .waitingForFocus { return text("身份验证已通过。", "Identity verified.") }
        if lock.requiresSetup {
            if let options, !options.touchID && !options.system {
                return text("这台 Mac 暂时无法验证身份，请检查系统设置。", "Authentication is unavailable. Check System Settings.")
            }
            return text("选择以后解锁 PersonOS 的方式，并验证一次。", "Choose how to unlock PersonOS and verify your identity.")
        }
        if lock.method == .system { return text("请使用 macOS 系统验证继续。", "Verify with macOS to continue.") }
        if lock.touchID == nil { return text("回到此窗口时会自动验证身份。", "Verification starts when you return to this window.") }
        if lock.touchID == .ready { return text("使用这台 Mac 的触控 ID 继续。", "Use Touch ID on this Mac to continue.") }
        return text("请先在这台 Mac 上设置触控 ID。", "Set up Touch ID on this Mac to continue.")
    }

    private func touchIDRow(_ state: FingerprintState) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "touchid").font(.system(size: 20)).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(text("触控 ID", "Touch ID")).font(.posTitle)
                Text(fingerDetail(state)).font(.posControl).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
            }
            Spacer(minLength: 6)
            if state == .ready {
                Label(text("已设置", "Set up"), systemImage: "checkmark.circle.fill").font(.posControl)
                    .foregroundStyle(POS.posTextSuccess)
            } else {
                Button(text("前往设置", "Open Settings")) { open("com.apple.Touch-ID-Settings.extension") }
                    .buttonStyle(POSChoice()).disabled(lock.busy).accessibilityLabel(text("设置触控 ID", "Set up Touch ID"))
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 18)
    }

    private func open(_ path: String) {
        settingsError = ""
        if let url = URL(string: "x-apple.systempreferences:" + path), NSWorkspace.shared.open(url) { return }
        settingsError = text("请从苹果菜单打开「系统设置」。", "Open System Settings from the Apple menu.")
    }

    private func fingerDetail(_ state: FingerprintState) -> String {
        switch state {
        case .ready: return text("已设置触控 ID。", "Touch ID is set up.")
        case .needsEnrollment: return text("在「触控 ID 与密码」中添加指纹。", "Add a fingerprint in Touch ID & Password.")
        case .unavailable: return text("触控 ID 不可用，请检查设置或连接支持触控 ID 的妙控键盘。",
                                       "Check your settings or connect a Magic Keyboard with Touch ID.")
        case .lockedOut: return text("触控 ID 已锁定。请先用密码解锁 Mac，再回来重试。",
                                     "Touch ID is locked. Unlock your Mac with your password, then try again.")
        }
    }
}

private struct VaultIcon: View {
    private let edge = Color(po: 0x444453)
    private let metal = LinearGradient(
        colors: [.white, Color(po: 0xECECF2), Color(po: 0xCDCED8)], startPoint: .topLeading, endPoint: .bottomTrailing)
    private let turned = AngularGradient(
        colors: [0xB6B7C7, 0xFFFFFF, 0xB2B3C2, 0xF6F6FA, 0xAAACBD, 0xFFFFFF, 0xB6B7C7].map(Color.init(po:)),
        center: .center)

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(LinearGradient(colors: [.white, Color(po: 0xC8C9D5), Color(po: 0x9C9EAC)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay { rim(28, color: edge.opacity(0.18)) }
                .shadow(color: edge.opacity(0.18), radius: 12, y: 10)
                .shadow(color: edge.opacity(0.12), radius: 2, y: 3)
            RoundedRectangle(cornerRadius: 27, style: .continuous)
                .fill(metal).overlay { rim(27, color: .white.opacity(0.8)) }
                .frame(width: 122, height: 120).offset(y: -1)
            ZStack {
                RoundedRectangle(cornerRadius: 19, style: .continuous).fill(edge.opacity(0.68))
                    .shadow(color: .white, radius: 0.5, y: 1)
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(metal)
                    .overlay { rim(18, color: .white.opacity(0.8)) }
                    .padding(2)
                VStack(spacing: 32) {
                    hinge
                    hinge
                }.offset(x: 51)
                dial
            }.frame(width: 104, height: 102).offset(y: -1)
        }.frame(width: 124, height: 124)
            .fixedSize().accessibilityHidden(true)
    }

    private func rim(_ radius: CGFloat, color: Color) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(color, lineWidth: 0.8)
    }

    private var hinge: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(LinearGradient(colors: [Color(po: 0xA5A6B5), .white, Color(po: 0xBBBDCB)],
                                 startPoint: .leading, endPoint: .trailing))
            .overlay { rim(2, color: edge.opacity(0.28)) }
            .frame(width: 9, height: 18)
            .shadow(color: edge.opacity(0.3), radius: 1, y: 1)
    }

    private var dial: some View {
        ZStack {
            Circle().fill(turned).overlay { Circle().strokeBorder(edge.opacity(0.3), lineWidth: 0.8) }
                .shadow(color: edge.opacity(0.25), radius: 3, y: 3)
            Circle().fill(LinearGradient(colors: [Color(po: 0x353645), Color(po: 0x5F6075)],
                                         startPoint: .top, endPoint: .bottom)).padding(3)
            Canvas { context, size in
                context.translateBy(x: size.width / 2, y: size.height / 2)
                for index in 0..<40 {
                    let major = index.isMultiple(of: 5)
                    let rect = CGRect(x: major ? -0.75 : -0.5, y: -29, width: major ? 1.5 : 1, height: major ? 5 : 2.5)
                    context.fill(Path(roundedRect: rect, cornerRadius: 0.6),
                                 with: .color(.white.opacity(major ? 0.96 : 0.6)))
                    context.rotate(by: .degrees(9))
                }
            }
            Circle().fill(turned).padding(13).shadow(color: .black.opacity(0.32), radius: 2, y: 2)
            Circle().fill(LinearGradient(colors: [Color(po: 0x8681B4), POS.posTextAccent],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay { Circle().strokeBorder(edge.opacity(0.35), lineWidth: 1) }.padding(16)
            Image(systemName: "lock.fill").font(.system(size: 17, weight: .medium)).foregroundStyle(.white)
        }.frame(width: 68, height: 68)
    }
}

/// Keep the system's live fingerprint control in the window, including during Stage Manager transitions.
@MainActor final class TouchIDPrompt: NSView {
    let fingerprint: LAAuthenticationView

    init(context: LAContext, prompt: LockPrompt) {
        fingerprint = LAAuthenticationView(context: context, controlSize: .regular)
        super.init(frame: .zero)
        let card = NSHostingView(rootView: TouchIDCard(fingerprint: fingerprint, prompt: prompt))
        card.sizingOptions = []
        card.autoresizingMask = [.width, .height]
        addSubview(card)
    }
    required init?(coder: NSCoder) { nil }

    func present(in host: NSView) {
        frame = host.bounds
        autoresizingMask = [.width, .height]
        host.addSubview(self)
        layoutSubtreeIfNeeded()
    }
}

private struct TouchIDCard: View {
    let fingerprint: LAAuthenticationView
    let prompt: LockPrompt

    private struct Sensor: NSViewRepresentable {
        let view: LAAuthenticationView
        func makeNSView(context: Context) -> LAAuthenticationView { view }
        func updateNSView(_ nsView: LAAuthenticationView, context: Context) {}
    }

    var body: some View {
        VStack(spacing: 0) {
            Sensor(view: fingerprint).fixedSize().frame(height: 64)
            Text(prompt.title).font(.system(size: 17, weight: .semibold)).padding(.top, 14)
            Text(prompt.english ? "Verify your identity with Touch ID." : "使用触控 ID 验证身份。")
                .font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 6)
            Button { fingerprint.context.invalidate() } label: {
                Text(prompt.cancel).frame(width: 158)
            }
            .keyboardShortcut(.cancelAction).controlSize(.large)
            .padding(.top, 22)
        }
        .padding(.vertical, 24).frame(width: 288)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.white.opacity(0.94))
                .shadow(color: .black.opacity(0.13), radius: 24, y: 9)
                .shadow(color: .black.opacity(0.07), radius: 1, y: 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.light)
        .ignoresSafeArea()
    }
}
