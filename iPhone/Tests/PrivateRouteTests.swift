import XCTest
@testable import PersonOS

final class PrivateRouteTests: XCTestCase {
    func testOnlyExplicitPrivateAddresses() {
        for ip in ["10.0.0.2", "100.64.0.1", "100.127.255.1", "192.168.1.4", "172.16.0.4", "172.31.0.2"] {
            XCTAssertTrue(LinkedMac.acceptsPrivateHost(ip), ip)
        }
        for ip in ["", "127.0.0.1", "10.01.1.1", "100.128.0.1", "100.63.2.1", "172.32.0.1", "172.15.2.5",
                   "192.169.0.1", "169.254.0.1", "192.168.0.300", "10.0.1", "10.0.0.1:80", "host.local", "8.8.8.8"] {
            XCTAssertFalse(LinkedMac.acceptsPrivateHost(ip), ip)
        }
    }

    func testRouteRotationPreservesOtherConnectionAndRejectsStaleUpdates() throws {
        let key = PairingKey(service: "test.private-route." + UUID().uuidString)
        defer { try? key.remove() }
        let link = LinkedMac(name: "Mac", host: "paired.local", port: 12002, key: Data(repeating: 42, count: 32))
        try key.store(link)
        let direct = try key.replace(link, privateHost: "10.0.0.7")
        let relay = try LinkRelay.fresh(server: "https://relay.example.test")
        XCTAssertThrowsError(try key.replace(link, relay: relay))
        let both = try key.replace(direct, relay: relay)
        XCTAssertEqual(both.privateHost, direct.privateHost)
        XCTAssertThrowsError(try key.replace(both, privateHost: "8.8.8.8"))
        let cleared = try key.replace(both, privateHost: nil)
        XCTAssertNil(cleared.privateHost)
        XCTAssertEqual(try key.load()?.relay, relay)
        XCTAssertEqual(try key.load()?.key, link.key)
    }

    func testServerOriginAndUntrustedPairingCode() async throws {
        for address in ["http://example.test", "https://u:p@example.test", "https://example.test/path",
                        "https://example.test/?q=0", "https://example.test/#fragment", "https://example.test:0"] {
            XCTAssertThrowsError(try LinkRelay.origin(address))
        }
        XCTAssertEqual(try LinkRelay.origin(" https://example.test:8443/ "), "https://example.test:8443")
        var link = LinkedMac(name: "Mac", host: "paired.local", port: 11500, key: Data(repeating: 9, count: 32))
        for index in 0...1 {
            link.privateHost = index == 0 ? "10.0.0.7" : nil
            link.relay = index == 1 ? try LinkRelay.fresh(server: "https://example.test") : nil
            let code = "personos-link:1:" + (try JSONEncoder().encode(link)).base64EncodedString()
            do { _ = try await LinkedMac.pair(code: code); XCTFail("Route injected by QR code") }
            catch { XCTAssertTrue(error.localizedDescription.contains("扫描")) }
        }
    }
}
