import SwiftUI
import LocalAuthentication

@main
struct PersonPhoneApp: App {
    @UIApplicationDelegateAdaptor(ApprovalPush.self) private var push

    var body: some Scene {
        WindowGroup {
            PhoneGate()
                .environmentObject(push)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .tint(Color(uiColor: .label))
        }
    }
}

private struct HealthRun: Equatable {
    let peer: String?
    let privateHost: String?
    let wake: UUID
}

/// Only backgrounding ends a session. System authentication can briefly make the scene inactive.
private struct PhoneGate: View {
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var push: ApprovalPush
    @State private var session: PhoneSession?
    @State private var authenticating: LAContext?
    @State private var promptOnEntry = true
    @State private var error: String?
    @State private var shortcut: Shortcut?
    @State private var draft = ""
    @State private var capturing = false
    @State private var captured = false
    @State private var lockedSync = UUID()
    @State private var curtain = UIView()

    var body: some View {
        Group {
            if capturing {
                LockedComposer(draft: $draft) { saved in
                    captured = saved
                    if saved { lockedSync = UUID() }
                    capturing = false
                }
            } else if let session {
                PhoneWorkspace(shortcut: $shortcut, draft: $draft, lock: lock)
                    .environment(session)
                    .task(id: HealthRun(peer: session.journalPeer, privateHost: session.mac?.privateHost, wake: session.health.wake)) {
                        if let mac = session.mac { await session.health.run(mac) }
                    }
            } else {
                VStack(spacing: 24) {
                    PersonMark().frame(width: 70)
                    Image("PersonWord").resizable().scaledToFit()
                        .frame(width: 148, height: 29)
                        .accessibilityLabel("PersonOS")
                    Button(action: requestUnlock) {
                        Image(systemName: "lock.open").font(.title2.weight(.medium)).frame(width: 58, height: 58).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(uiColor: .systemBackground)).background(Color.primary, in: Circle())
                    .accessibilityLabel("解锁").disabled(authenticating != nil)
                    Button {
                        open(.record)
                    } label: {
                        Image(systemName: draft.isEmpty ? "square.and.pencil" : "pencil.and.list.clipboard").font(.title3)
                            .frame(width: 54, height: 48).contentShape(Rectangle())
                    }.accessibilityLabel(draft.isEmpty ? "快速记录" : "解锁继续编辑")
                    .disabled(authenticating != nil)
                    if captured {
                        Label("已存到此 iPhone", systemImage: "checkmark.circle")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let error {
                        Text(error).foregroundStyle(.secondary).font(.subheadline).multilineTextAlignment(.center)
                    }
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PhonePaper())
            }
        }
        .task(id: phase == .active ? (session?.journalWake ?? lockedSync) : nil) {
            guard phase == .active else { return }
            await JournalSync.run(library: NoteLibrary(), key: PairingKey(), session: session)
        }
        .task(id: phase == .active) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                do {
                    if let session {
                        if let oldest = session.deleted.last?.deletedAt,
                           oldest + JournalChange.retention <= Date().timeIntervalSince1970 {
                            try session.reloadNotes()
                        }
                    } else {
                        _ = try NoteLibrary().load()
                    }
                } catch { session?.journalProblem = error.localizedDescription }
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .onChange(of: push.review, initial: true) { _, review in
            if review != nil { requestUnlock() }
        }
        .onChange(of: push.cloudReview, initial: true) { _, review in
            if review != nil { requestUnlock() }
        }
        .onOpenURL { url in
            guard let route = Shortcut(url: url), !capturing else { return }
            open(route)
        }
        .onChange(of: phase, initial: true) { _, next in
            if next == .active {
                JournalRefresh.cancelFlush()
                curtain.removeFromSuperview()
            } else if next == .background {
                if let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState != .unattached })?.keyWindow {
                    curtain.frame = window.bounds
                    curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    curtain.backgroundColor = .systemGroupedBackground
                    window.addSubview(curtain)
                }
                push.schedule()
                JournalRefresh.schedule()
                if captured || (session?.pendingJournals ?? 0) > 0 { JournalRefresh.flush() }
                lock()
                promptOnEntry = true
            }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            // Let a widget's write-only URL claim this entry before opening the library.
            await Task.yield()
            if !Task.isCancelled, promptOnEntry { requestUnlock() }
        }
    }

    private func open(_ route: Shortcut) {
        captured = false
        error = nil
        if route == .record, session == nil, draft.isEmpty {
            promptOnEntry = false
            authenticating?.invalidate()
            authenticating = nil
            shortcut = nil
            capturing = true
        } else {
            shortcut = route
            requestUnlock()
        }
    }

    private func lock() {
        promptOnEntry = false
        capturing = false
        captured = false
        authenticating?.invalidate()
        authenticating = nil
        if session != nil { push.review = nil; push.cloudReview = nil; push.responseMessage = nil }
        session?.close()
        session = nil
        shortcut = nil
        error = nil
    }

    private func requestUnlock() {
        guard !capturing, authenticating == nil, session == nil else { return }
        guard phase == .active else { promptOnEntry = true; return }
        promptOnEntry = false
        error = nil
        let auth = LAContext()
        authenticating = auth
        Task {
            guard auth === authenticating else { return }
            defer {
                auth.invalidate()
                if auth === authenticating { authenticating = nil }
            }
            do {
                guard try await auth.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁 PersonOS"),
                      auth === authenticating, phase != .background else { return }
                session = PhoneSession()
            } catch {
                guard auth === authenticating else { return }
                shortcut = nil
                push.review = nil
                push.cloudReview = nil
                self.error = (error as? LAError)?.code == .passcodeNotSet
                    ? "请先为 iPhone 设置锁屏密码。" : "未解锁，请重试。"
            }
        }
    }
}

struct PhoneWorkspace: View {
    @Environment(PhoneSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var push: ApprovalPush
    @StateObject private var cloud = PersonCloud()
    @StateObject private var appleSync = PersonAppleSync()
    @State private var navigation = PhoneNavigation()
    @State private var navigationID = UUID()
    @Binding var shortcut: Shortcut?
    @Binding var draft: String
    let lock: () -> Void

    private var reviewPending: Bool { push.review != nil || push.cloudReview != nil }

    private func routeReview() {
        guard reviewPending, !navigation.composing, navigation.sheet == nil else { return }
        navigation.select(.approvals)
    }

    var body: some View {
        @Bindable var route = navigation
        TabView(selection: $route.tab) {
            Tab("记录", systemImage: "house", value: .timeline) {
                TimelineViewPhone(memory: false, lock: lock, draft: $draft)
                    .id(navigation.timelineID)
                    .toolbar(.hidden, for: .tabBar)
            }
            Tab("记忆", systemImage: "square.stack.3d.up", value: .memory) {
                TimelineViewPhone(memory: true, lock: lock, draft: $draft).toolbar(.hidden, for: .tabBar)
            }
            Tab("审计与授权", systemImage: "checkmark.shield", value: .approvals) {
                AccessInbox().toolbar(.hidden, for: .tabBar)
            }
        }
        .id(navigationID)
        .sheet(item: $route.sheet, onDismiss: routeReview) { sheet in
            switch sheet {
            case .settings: DeviceSettings(lock: lock)
            case .health:
                NavigationStack {
                    HealthSettings(connection: session.health)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { navigation.sheet = nil }
                            }
                        }
                }
            case .tags: TagBrowser { path in navigation.open(.search("#" + path)) }
            case .editor: NoteComposer(draft: $draft, saved: { navigation.savedEntry += 1 })
            case .attachment: JournalCapture(draft: $draft, saved: { navigation.savedEntry += 1 })
            }
        }
        .environment(navigation)
        .environmentObject(cloud)
        .environmentObject(appleSync)
        .onChange(of: push.review, initial: true) { _, _ in routeReview() }
        .onChange(of: push.cloudReview, initial: true) { _, _ in routeReview() }
        .onChange(of: navigation.composing) { _, active in if !active { routeReview() } }
        .onChange(of: session.mac?.relay, initial: true) { _, _ in
            Task {
                guard !session.closed, session.pairingError == nil else { return }
                await push.reconcile(session.mac)
            }
        }
        .onChange(of: shortcut, initial: true) { _, route in
            guard let route else { return }
            if route == .health && !navigation.composing && navigation.sheet == nil {
                navigation.present(.health)
            } else if route == .record && navigation.sheet == nil {
                navigation.timelineID = UUID()
                navigation.open(.write)
            } else if !navigation.composing && navigation.sheet == nil {
                navigationID = UUID()
                navigation.select(route == .approvals ? .approvals : .timeline)
            }
            shortcut = nil
        }
        .onAppear {
            cloud.start()
            appleSync.start()
        }
        .onDisappear {
            cloud.stop()
            appleSync.stop()
        }
        .task(id: phase == .active ? cloud.pushScope : nil) {
            guard phase == .active, !session.closed else { return }
            await push.reconcileCloud(cloud)
        }
        .task(id: phase == .active ? session.photoWake : nil) {
            guard phase == .active else { return }
            await session.deliverPhotos()
        }
        .task(id: phase == .active ? session.device : nil) {
            guard phase == .active, session.mac != nil else { return }
            while !Task.isCancelled && !session.closed {
                await session.refresh()
                if !session.closed && !Task.isCancelled, case .retry = push.registration {
                    await push.reconcile(session.mac)
                }
                do { try await Task.sleep(for: .seconds(session.connectionError == nil ? 3 : 10)) }
                catch { break }
            }
        }
    }
}
