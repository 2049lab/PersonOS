import SwiftUI
import WebKit
import XCTest

@testable import PersonOS

@MainActor
final class KnowledgeReaderTests: XCTestCase {
    private func wait(until condition: () async throws -> Bool) async throws {
        for _ in 0..<100 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ReaderError.timedOut
    }

    private enum ReaderError: Error { case timedOut }

    func testReadFilteredDeckAndReturn() async throws {
        let sample = #"""
            [{"id":"tree","title":"树冠","content":"树冠由枝叶构成。","view":{"group":"自然"}},
             {"id":"book","title":"装帧","content":"书籍的装帧设计。","view":{"group":"阅读"}},
             {"id":"pond","title":"池塘","content":"水面倒映树冠。","view":{"group":"自然"}}]
            """#
        let (shelf, window, web) = try await mount(sample)
        defer {
            shelf.closeReader()
            window.isHidden = true
        }
        XCTAssertFalse(web.configuration.websiteDataStore.isPersistent)
        try await wait {
            try await web.evaluateJavaScript("document.querySelectorAll('.tile').length") as? Int == 3
        }
        let count = try await web.evaluateJavaScript(
            """
            const group = document.querySelector('#group');
            group.value = '自然';
            group.dispatchEvent(new Event('change'));
            document.querySelector('#walk').click();
            document.querySelectorAll('.tile').length
            """)
        XCTAssertEqual(count as? Int, 2)
        try await wait { self.detail(in: window) != nil }
        let detail = try XCTUnwrap(self.detail(in: window))
        let heading = "document.querySelector('article h1').textContent"
        let first = try await detail.evaluateJavaScript(heading)
        _ = try await detail.evaluateJavaScript("document.querySelector('#next').click()")
        try await wait {
            try await detail.evaluateJavaScript("document.querySelector('#counter').innerText") as? String
                == "2 / 2"
        }
        let second = try await detail.evaluateJavaScript(heading)
        XCTAssertEqual(Set([first, second].compactMap { $0 as? String }), ["池塘", "树冠"])
        _ = try await detail.evaluateJavaScript("document.querySelector('#all').click()")
        try await wait { self.detail(in: window) == nil }
        let left = try await web.evaluateJavaScript("document.querySelectorAll('.tile').length")
        XCTAssertEqual(left as? Int, 2)
    }

    func testPartialShelfKeepsAllCardsReachableAndCancelsOldBatches() async throws {
        let cards = (1...180).map { ["id": "id\($0)", "title": "Title \($0)", "content": "Sample"] }
        let (reader, window, grid) = try await mount(String(decoding: try JSONEncoder().encode(cards), as: UTF8.self))
        defer { reader.closeReader(); window.isHidden = true }
        let first = try await grid.evaluateJavaScript("""
            (() => {
                const group = document.querySelector('#group');
                group.dispatchEvent(new Event('change'));
                const n = document.querySelectorAll('.tile').length;
                const last = window.shelfPosition('id180', false, true);
                group.value = 'missing';
                group.dispatchEvent(new Event('change'));
                return [n, !!last, document.querySelectorAll('.tile').length];
            })()
            """) as? [Any]
        XCTAssertEqual(first?[0] as? Int, 40)
        XCTAssertEqual(first?[1] as? Bool, true)
        XCTAssertEqual(first?[2] as? Int, 40)
        try await wait {
            try await grid.evaluateJavaScript("document.querySelectorAll('.tile').length") as? Int == 180
        }
    }

    func testPartialTileKeepsScrollOffsetUntilPageTurn() async throws {
        let cards = (1...60).map { ["id": "c\($0)", "title": "Card \($0)", "content": "Sample"] }
        let (reader, window, grid) = try await mount(
            String(decoding: try JSONEncoder().encode(cards), as: UTF8.self))
        defer {
            reader.closeReader()
            window.isHidden = true
        }
        let delta = try await grid.evaluateJavaScript(
            """
            (() => {
                const list = document.querySelector('#shelf');
                const tile = document.querySelector('[data-id="c31"]');
                list.scrollTop = tile.offsetTop - 58;
                const initial = tile.getBoundingClientRect().top;
                tile.click();
                return window.shelfPosition('c31', false).y - initial;
            })()
            """)
        XCTAssertEqual(delta as? Double, 0)
        try await wait { self.detail(in: window) != nil }
        let second = try await grid.evaluateJavaScript(
            "document.querySelector('[data-id=c31]').getBoundingClientRect().top")
        XCTAssertEqual(try XCTUnwrap(second as? Double), 58, accuracy: 1)
    }

    func testImmediateBackAndReopenDoesNotLeaveASecondLayer() async throws {
        let (reader, window, grid) = try await mount(
            #"[{"id":"a","title":"A","content":"First"},{"id":"b","title":"B","content":"Second"}]"#)
        defer {
            reader.closeReader()
            window.isHidden = true
        }
        for index in [0, 1, 0] {
            _ = try await grid.evaluateJavaScript("document.querySelectorAll('.tile')[\(index)].click()")
            try await wait { self.detail(in: window) != nil }
            let pane = try XCTUnwrap(detail(in: window))
            let heading = try await pane.evaluateJavaScript("document.querySelector('article h1').textContent")
            XCTAssertEqual(heading as? String, index == 0 ? "A" : "B")
            _ = try await pane.evaluateJavaScript("document.querySelector('#all').click()")
            try await wait { window.subviews.compactMap { $0 as? KnowledgeZoom }.allSatisfy { $0.isClosing } }
            grid.gestureRecognizers?.compactMap { $0 as? KnowledgeGridContact }.first?.onContact?()
            XCTAssertNil(detail(in: window))
            XCTAssertFalse(window.subviews.contains { $0 is KnowledgeZoom })
        }
    }

    func testSlowEdgeReleaseAndFlick() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let width = window.bounds.width
        let grid = UIView(frame: window.bounds)
        window.addSubview(grid)
        window.isHidden = false
        defer { window.isHidden = true }
        for (fraction, speed, hold, dismiss) in [
            (0.28, 0.0, 0.0, false), (0.28, 450.0, 0.48, false), (0.26, 940.0, 0.32, false),
            (0.36, 0.0, 0.4, true), (0.12, 940.0, 0.0, true)
        ] {
            let layer = KnowledgeZoom(window: window, grid: grid, tile: CGRect(x: 16, y: 300, width: 190, height: 245)) {}
            let reader = UIView()
            UIView.performWithoutAnimation { layer.open(reader) }
            layer.handleEdge(.began, movement: .init(x: 10, y: 0), speed: 400)
            let movement = CGPoint(x: width * fraction, y: 0)
            layer.handleEdge(.changed, movement: movement, speed: speed, time: 1)
            layer.handleEdge(.ended, movement: movement, speed: speed, time: 1 + hold)
            XCTAssertEqual(layer.isClosing, dismiss, "Distance \(fraction), speed \(speed)")
            layer.finish()
        }
    }

    func testInterruptOpeningFromLeftAndScrollDuringReturn() async throws {
        let (reader, window, grid) = try await mount(#"[{"id":"a","title":"A","content":"Start"}]"#)
        defer {
            reader.closeReader()
            window.isHidden = true
        }
        _ = try await grid.evaluateJavaScript("document.querySelector('.tile').click()")
        var zoom: KnowledgeZoom?
        for _ in 0..<500 {
            zoom = window.subviews.compactMap { $0 as? KnowledgeZoom }.first
            if zoom?.waiting == false { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let layer = try XCTUnwrap(zoom)
        let card = try XCTUnwrap(detail(in: window)?.superview)
        try await Task.sleep(for: .milliseconds(60))
        if !UIAccessibility.isReduceMotionEnabled {
            let visible = try XCTUnwrap(card.layer.presentation())
            XCTAssertLessThan(visible.affineTransform().a, 1)
        }
        layer.handleEdge(.began, movement: .init(x: 12, y: 0), speed: 630)
        let start = card.center
        layer.handleEdge(.changed, movement: .init(x: 80, y: 0), speed: 680)
        if !UIAccessibility.isReduceMotionEnabled { XCTAssertGreaterThan(card.center.x, start.x) }
        layer.handleEdge(.ended, movement: .init(x: 100, y: 0), speed: 900)
        XCTAssertTrue(layer.isClosing)
        XCTAssertFalse(layer.isUserInteractionEnabled)
        let firstTouch = try XCTUnwrap(grid.gestureRecognizers?.compactMap { $0 as? KnowledgeGridContact }.first)
        firstTouch.onContact?()
        XCTAssertNil(layer.superview)
        XCTAssertNil(detail(in: window))
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertNil(detail(in: window))
    }

    private func mount(_ json: String) async throws -> (KnowledgeShelfController, UIWindow, WKWebView) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let reader = KnowledgeShelfController(json: json) { XCTFail("Load failed") }
        window.rootViewController = reader
        window.makeKeyAndVisible()
        let grid = try XCTUnwrap(reader.view.subviews.compactMap { $0 as? WKWebView }.last)
        try await wait {
            let count = try await grid.evaluateJavaScript("document.querySelectorAll('.tile').length")
            return (count as? Int ?? 0) > 0
        }
        return (reader, window, grid)
    }

    private func detail(in parent: UIView) -> WKWebView? {
        if let web = parent as? WKWebView, !web.accessibilityElementsHidden,
            web.accessibilityIdentifier == "knowledge.detail"
        {
            return web
        }
        for view in parent.subviews {
            if let result = detail(in: view) { return result }
        }
        return nil
    }
}
