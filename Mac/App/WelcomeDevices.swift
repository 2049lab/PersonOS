import CoreFoundation
import Foundation

/// Onboarding can start a new connection, never edit a paired device or change its grants.
@MainActor final class WelcomeDevices {
    private enum State: String {
        case local, waiting, paired, hosting, unavailable

        var mode: Int {
            switch self {
            case .local, .unavailable: 0
            case .waiting, .paired: 1
            case .hosting: 2
            }
        }

        func reply(_ message: String, isolated: Bool = false, expiry: Date? = nil) -> [String: Any] {
            ["mode": mode, "state": rawValue, "message": message, "available": !isolated && self != .unavailable,
             "isolated": isolated, "expiresIn": max(0, Int(ceil(expiry?.timeIntervalSinceNow ?? 0)))]
        }
    }

    private weak var model: PersonModel?
    private var requestID: UUID?
    private var saving = false

    init(model: PersonModel) { self.model = model }

    private func text(_ chinese: String, _ english: String) -> String {
        let en = UserDefaults.standard.object(forKey: "personos.welcome.en") as? Bool
            ?? !(Locale.preferredLanguages.first ?? "zh").hasPrefix("zh")
        return en ? english : chinese
    }

    private var locked: LocalFailure {
        LocalFailure(text("请解锁后重新打开介绍。", "Unlock PersonOS and reopen setup."))
    }

    deinit {
        if let id = requestID {
            Task { @MainActor [weak model] in
                guard let studio = model?.localAccess.studio, studio.joining?.id == id else { return }
                studio.cancelPairing()
            }
        }
    }

    func handle(_ payload: [String: Any]) async throws -> [String: Any] {
        guard let model, model.canPresent, model.setupStage != nil, !Task.isCancelled else {
            throw locked
        }
        guard let act = payload["act"] as? String, act == "status" || act == "save" else {
            throw LocalFailure(text("无法识别设备操作。", "Unknown device action."))
        }
        let mode: Int?
        if act == "save" {
            guard !saving, let value = payload["mode"] as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID(), let number = value as? Int,
                  (0...2).contains(number) else {
                throw LocalFailure(text("请重新选择设备模式。", "Choose a device option again."))
            }
            mode = number
        } else {
            mode = nil
        }

        // The separate installation deliberately does not start Studio or restore its credentials.
        if Library.separateInstall || ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil {
            let message = text("独立资料库仅支持本机使用，无法连接或托管其他设备。",
                               "This separate library is local to this Mac. Device pairing and hosting are unavailable.")
            guard mode == nil || mode == 0 else { throw LocalFailure(message) }
            return State.local.reply(message, isolated: true)
        }

        let studio = model.localAccess.studio
        guard let mode else { return snapshot(studio) }
        guard studio.current else { throw locked }

        if let copy = payload["copy"] {
            guard let flag = copy as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue,
                  mode == 1, let request = studio.joining, request.id == requestID, request.expires > Date()
            else { throw LocalFailure(text("请先生成有效的配对请求。", "Create a new pairing request first.")) }
            // Keep the one-time secret out of the web view and clear the local clipboard on its timer.
            guard AgentClipboard.copy(request.code) else {
                throw LocalFailure(text("未能复制，请重试。", "Couldn't copy. Please try again."))
            }
            return State.waiting.reply(text("已复制，请在主机的「个人主机」中粘贴并批准。",
                                            "Copied. Paste and approve the request on the host Mac."), expiry: request.expires)
        }

        if let request = studio.joining, request.id == requestID, mode == 0 {
            studio.cancelPairing()
            requestID = nil
            return snapshot(studio)
        }
        let status = state(studio)
        guard status != .unavailable else {
            throw LocalFailure(deviceIssue)
        }
        if status.mode == mode {
            if mode == 0 { return State.local.reply(localOnly) }
            return snapshot(studio)
        }
        guard status == .local else {
            throw LocalFailure(text("请先取消配对，或在「个人主机」中更改已有连接。",
                                    "Cancel the pending request or change your existing connection in host settings."))
        }

        if mode == 1 {
            let address = (payload["address"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard address != "127.0.0.1", StudioWire.accepts(address) else {
                throw LocalFailure(text("请输入主机的 .local 名称、专网 IPv4 或完整的 .ts.net 名称。",
                                        "Enter a .local hostname, private IPv4 address or full .ts.net hostname."))
            }
            try studio.join(address: address)
            guard let request = studio.joining else { throw LocalFailure(pairingIssue) }
            requestID = request.id
        } else {
            saving = true
            defer { saving = false }
            try await studio.authenticate(text("允许逐台批准的 Mac 连接这台个人主机",
                                               "Host this library for Macs you approve individually"))
            guard model.canPresent, model.setupStage != nil, !Task.isCancelled,
                  state(studio) == .local else {
                throw LocalFailure(text("设备状态已变化，请重新确认。", "Device settings changed. Please confirm again."))
            }
            try studio.host(enabled: true, background: false, phone: false)
        }
        return snapshot(studio)
    }

    private func state(_ studio: StudioGateway) -> State {
        guard studio.current else { return .unavailable }
        if studio.config.upstream != nil { return .paired }
        if studio.serving { return .hosting }
        if let request = studio.joining {
            return request.id == requestID && request.expires > Date() ? .waiting : .unavailable
        }
        guard studio.config.peers.isEmpty, studio.pairingName == nil,
              studio.issue.isEmpty || requestID != nil else { return .unavailable }
        return .local
    }

    private var localOnly: String {
        text("只用这台 Mac，以后可以随时添加设备。", "Use this Mac only. You can add devices later.")
    }

    private var pairingIssue: String {
        text("配对未完成，请检查主机地址并重新生成请求。", "Pairing didn't finish. Check the host address and try again.")
    }

    private var deviceIssue: String {
        text("请在「个人主机」中检查现有设备设置。", "Check your existing devices in host settings.")
    }

    private func snapshot(_ studio: StudioGateway) -> [String: Any] {
        let status = state(studio)
        switch status {
        case .local:
            return status.reply(requestID == nil ? localOnly : pairingIssue)
        case .waiting:
            return status.reply(text("请复制配对请求，到主机的「个人主机」中粘贴并批准。",
                                     "Copy the request and approve it in settings on the host Mac."), expiry: studio.joining?.expires)
        case .paired:
            return status.reply(studio.browsing
                ? text("已配对，可浏览主机授权的资料。", "Paired. You can browse sources approved on the host Mac.")
                : text("已配对，主机尚未授权浏览。", "Paired. The host hasn't granted browsing access."))
        case .hosting:
            return status.reply(text("已开启托管，请在「个人主机」中逐台批准设备。",
                                     "Hosting is on. Approve each device in host settings."))
        case .unavailable:
            return status.reply(deviceIssue)
        }
    }
}
