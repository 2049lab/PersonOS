import AppKit
import WebKit

/// Load the shipped WebKit reader and exercise every figure from a temporary course import.
@main
enum ReaderCheck {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        let resource = URL(fileURLWithPath: args[1], isDirectory: true)
        let input = try Data(contentsOf: URL(fileURLWithPath: args[2]))
        struct Output: Decodable { let rows: [Page] }
        struct Page: Decodable { let id, title, html, text, figures: String }
        let rows = try JSONDecoder().decode(Output.self, from: input).rows
        NSApplication.shared.setActivationPolicy(.accessory)
        let width = Double(ProcessInfo.processInfo.environment["READER_QA_WIDTH"] ?? "") ?? 854
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 780))
        let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: width, height: 780),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.orderBack(nil)
        view.loadFileURL(resource.appendingPathComponent("reader.html"), allowingReadAccessTo: resource)
        for _ in 0..<200 {
            if !view.isLoading, try await view.evaluateJavaScript("typeof showPage") as? String == "function" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let check = """
            showPage(title, html, text, figures, size)
            if (!article.textContent.trim()) throw Error("empty page")
            const count = JSON.parse(figures).length
            const plots = [...article.querySelectorAll(".chart")]
            if (plots.length !== count || charts.size !== count) throw Error("missing chart " + article.querySelector("[data-failed]")?.dataset.failed)
            if (document.documentElement.scrollWidth > innerWidth + 1) {
                const node = [...article.children].find(child=>child.scrollWidth>child.clientWidth+32)
                throw Error("horizontal overflow " + node?.tagName + " " + node?.scrollWidth)
            }
            for (const plot of plots) {
                const chart = charts.get(plot)
                if (!chart?.getOption()?.series?.length || !plot.querySelector('canvas')?.width) throw Error("blank canvas")
                if (!chart.getZr().storage.getDisplayList(true).length) throw Error("no marks")
                const field = plot.parentElement.querySelector("input")
                if (field) {
                    const before = plot.parentElement.querySelector(".output").textContent
                    field.stepUp()
                    field.dispatchEvent(new Event("input", {bubbles:true}))
                    if (before === plot.parentElement.querySelector(".output").textContent) throw Error("lab did not update")
                }
                plot.parentElement.querySelector("header button").click()
                if (!panel.open || !enlarged.querySelector("canvas")?.width) throw Error("expand")
                closeFull()
                if (charts.size !== count) throw Error("close")
            }
            return count
            """
        var failures = 0
        var figures = 0
        let pages = rows
        let size = Int(ProcessInfo.processInfo.environment["READER_QA_SIZE"] ?? "") ?? 16
        for row in pages {
            do {
                let value: Any = try await withCheckedThrowingContinuation { continuation in
                    view.callAsyncJavaScript(check,
                        arguments:["title":row.title, "html":row.html, "text":row.text, "figures":row.figures, "size":size], in:nil, in:.page) {
                            continuation.resume(with: $0)
                        }
                }
                figures += value as? Int ?? 0
                if let folder = ProcessInfo.processInfo.environment["READER_QA_DIR"],
                   ["strategy-profit-ledger-boundaries", "option-strategy-payoff-lab", "bias-factor-computation-chain", "mom160-fwd7-course-map", "compounding-wealth-toy"].contains(where: row.figures.contains) {
                    _ = try await view.evaluateJavaScript("document.querySelector('figure').scrollIntoView()")
                    let image = try await view.takeSnapshot(configuration: nil)
                    if let bytes = image.tiffRepresentation {
                        let path = URL(fileURLWithPath: folder).appendingPathComponent("page-\(figures).png")
                        try NSBitmapImageRep(data: bytes)?.representation(using: .png, properties: [:])?.write(to: path)
                    }
                }
            } catch {
                print("FAIL", row.id, String(describing: (error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error))
                failures += 1
            }
        }
        print("Pages", pages.count, "figures", figures, "failures", failures)
        if failures > 0 || figures == 0 { exit(1) }
    }
}
