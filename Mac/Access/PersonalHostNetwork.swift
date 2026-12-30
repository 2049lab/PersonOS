import Foundation

/// Read-only discovery. Network membership never issues PersonOS credentials.
struct PersonalHostNetwork: Sendable {
    struct Device: Identifiable, Sendable {
        let name: String
        let address: String
        let online: Bool
        var id: String { address }
    }
    let address: String
    let peers: [Device]

    static func isTailIP(_ value: String) -> Bool {
        value.hasPrefix("100.") && LinkedMac.acceptsPrivateHost(value)
    }

    private struct Status: Decodable {
        struct Machine: Decodable {
            var HostName: String?
            var DNSName: String?
            var TailscaleIPs: [String]?
            var Online: Bool?
            var address: String? { TailscaleIPs?.first(where: PersonalHostNetwork.isTailIP) }
        }
        let BackendState: String
        let `Self`: Machine?
        let Peer: [String: Machine]?
    }

    init(status: Data) throws {
        guard status.count <= 8 * 1024 * 1024, let info = try? JSONDecoder().decode(Status.self, from: status),
              info.BackendState == "Running", let local = info.Self?.address
        else { throw LinkFailure(String(localized: "请先在 Tailscale 中登录并连接专网。")) }
        address = local
        var seen = Set([local])
        peers = (info.Peer ?? [:]).values.compactMap { machine -> Device? in
            guard let ip = machine.address, seen.insert(ip).inserted else { return nil }
            let label = machine.DNSName?.split(separator: ".").first.map(String.init) ?? machine.HostName ?? ip
            return Device(name: String(label.prefix(63)), address: ip, online: machine.Online == true)
        }.sorted { lhs, rhs in
            lhs.online == rhs.online ? lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending : lhs.online
        }
    }

    static func discover() async throws -> PersonalHostNetwork {
        try await Task.detached(priority: .userInitiated) {
            let paths = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale",
                         "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"]
            guard let path = paths.first(where: FileManager.default.isExecutableFile(atPath:))
            else { throw LinkFailure(String(localized: "未找到 Tailscale。也可直接输入主机的专网地址。")) }
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["status", "--json"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
            defer {
                timeout.cancel()
                if process.isRunning { process.terminate() }
                try? output.fileHandleForReading.close()
            }
            var bytes = Data()
            while let chunk = try output.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
                guard bytes.count + chunk.count <= 8 * 1024 * 1024 else { throw LinkFailure(String(localized: "设备列表过大，请手动输入地址。")) }
                bytes.append(chunk)
            }
            process.waitUntilExit()
            return try PersonalHostNetwork(status: bytes)
        }.value
    }
}
