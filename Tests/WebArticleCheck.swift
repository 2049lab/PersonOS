import Foundation

@main
enum WebArticleCheck {
    static func main() throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil else {
            throw LocalFailure("Run only in an isolated library.")
        }
        let archive = try Archive(browserOnly: true)
        var capture = Capture(id: UUID().uuidString, kind: "page", url: "https://sample.invalid/doc",
                              title: "One / Two", text: "## First\n\n![][pos-1]\n\n![][pos-2]", source: "Example")
        let pixel = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let refs = [["data": pixel], ["url": "https://sample.invalid/photo.png", "data": "data:text/html;base64,SGk="]]
        let bytes = try WebArticle.prepare(["author": "N", "images": refs], capture: &capture)
        precondition(!capture.text.contains("base64") && !capture.attachment.contains("/"))
        let saved = try archive.save(capture, channel: "browser", image: bytes)
        defer { try? archive.remove(saved.id) }
        var annotated = saved
        annotated.note = "New note"
        let update = try archive.save(annotated, channel: "browser", annotation: true)
        let info = WebArticle.read(update)
        precondition(info?.count == 2 && info?.offline == 1 && info?.author == "N")
        precondition(update.note == "New note" && saved.blobPath == update.blobPath)
        let file = Library.url(update.blobPath!, under: Library.kristal)!
        let read = try Data(contentsOf: file)
        precondition(read == bytes)
        let body = WebArticle.body(String(decoding: read, as: UTF8.self))
        precondition(body.hasPrefix("## First") && body.contains(pixel) && !body.contains("text/html"))
        for invalid in [["url":"file:///not-an-image"], ["data":"data:image/png;base64,ZmFrZQ=="]] {
            do {
                _ = try WebArticle.prepare(["images":[invalid]], capture: &capture)
                preconditionFailure("Accepted an invalid image")
            } catch is LocalFailure {}
        }
        print("PASS  Web article source links, offline Markdown, annotation and invalid image rejection")
    }
}
