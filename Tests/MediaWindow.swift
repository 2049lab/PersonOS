import AVKit
import Carbon.HIToolbox
import AppKit
import SwiftUI
import PhotosUI

@main @MainActor
enum MediaWindowSmoke {
    private static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw LocalFailure(message) }
    }

    private static func media(_ id: String, _ stamp: String, movie: Bool) -> Event {
        Event(
            DBRow(values: [
                "id": id, "local_time": stamp, "path": movie ? "demo.mov" : "still.png",
                "kind": movie ? "video" : "photo", "width": movie ? "240" : "384",
                "height": movie ? "160" : "216", "duration_ms": movie ? "2000" : "0",
            ]))
    }

    private static func fixture(_ model: PersonModel) async throws -> Event {
        let video = media("movie", "2024-03-02T19:00:00", movie: true)
        let image = media("photo", "2024-03-02T18:00:00", movie: false)
        let earlier = media("earlier", "2024-03-01T19:00:00", movie: true)
        let recording = Capture(id: "audio", kind: "audio", url: "", title: "合成静音",
            text: "", source: "录音", occurred: video.date.timeIntervalSince1970 - 120, timeSource: "媒体创建")
        // Filter changes reload the real index. Keep the gallery fixture in the isolated library.
        let db = try SQL(Library.imported)
        try db.run("""
            CREATE TABLE timeline_media (
            id TEXT PRIMARY KEY, kind TEXT, local_time TEXT, path TEXT,
            live_path TEXT, width INTEGER, height INTEGER, duration_ms INTEGER)
            """)
        for item in [video, image, earlier] {
            try db.run("INSERT INTO timeline_media VALUES(?,?,?,?,'',240,160,2000)",
                       [String(item.id.dropFirst("media-".count)), item.isMovie ? "video" : "photo", item.stamp, item.path])
        }
        let audio = Event(try Archive().save(recording, channel: "files",
            file: Library.attachments.appendingPathComponent("silent.wav")))
        model.selected = video.date
        model.reload()
        try await wait("Timeline did not load the gallery") { !model.fetching }
        try check(model.timelineRecords.events.map(\.id) == [video.id, audio.id, image.id, earlier.id],
                  "Incomplete gallery fixture")
        model.detail = video
        try check(
            model.adjacentMedia(-1) == nil && model.adjacentMedia(1)?.id == image.id,
            "Gallery must skip non-gallery audio and stop at the newest entry")
        model.category = .video
        try check(model.adjacentMedia(1)?.id == earlier.id, "Video filter ignored")
        try await wait("Video filter did not settle") { !model.fetching }
        try check(model.timelineRecords.events.count == 2 && model.adjacentMedia(1)?.id == earlier.id,
                  "Filtered list must follow its visible order")
        model.category = .all
        try await wait("Gallery filter did not clear") { !model.fetching }
        model.moveMedia(1)
        try check(
            model.detail?.id == image.id && model.adjacentMedia(-1)?.id == video.id
                && model.adjacentMedia(1)?.id == earlier.id, "List order or scope ignored")
        model.query = "synthetic"
        model.found = [earlier, image]
        try check(
            model.adjacentMedia(-1)?.id == earlier.id && model.adjacentMedia(1) == nil,
            "Search navigation leaked outside the result list")
        model.query = ""
        model.found = []
        model.detail = video
        print("PASS  month, list, category, search bounds and audio exclusion")
        return audio
    }

    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private static func player(in root: NSView, file: String) -> AVPlayerView? {
        descendants(root).compactMap { $0 as? AVPlayerView }.first { view in
            guard let item = view.player?.currentItem, let asset = item.asset as? AVURLAsset else { return false }
            return asset.url.lastPathComponent == file && item.status == .readyToPlay
        }
    }

    private static func hasFullSizePhoto(in root: NSView) -> Bool {
        // The large, aspect-fitted backing layer distinguishes the photo from timeline thumbnails.
        for view in descendants(root) where view.bounds.width > 800 {
            for layer in view.layer?.sublayers ?? [] where layer.contentsGravity == .resizeAspect {
                guard layer.bounds.width > 800, let contents = layer.contents,
                    CFGetTypeID(contents as CFTypeRef) == CGImage.typeID
                else { continue }
                let image = contents as! CGImage
                if image.width == 384 && image.height == 216 { return true }
            }
        }
        return false
    }

    private static func wait(_ message: String, until ready: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        while !ready() {
            try check(ProcessInfo.processInfo.systemUptime < deadline, message)
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    private static func verifyLivePhoto(_ window: NSWindow, _ root: NSView, _ model: PersonModel) async throws {
        var event = media("paired", "2024-03-02T18:35:00", movie: false)
        event.live = "demo.mov"
        model.detail = event
        try await wait("Opening the pair did not start silent playback") {
            if let native = descendants(root).compactMap({ $0 as? PHLivePhotoView }).first {
                return native.isMuted && native.alphaValue > 0
            }
            let fallback = player(in: root, file: "demo.mov")
            return fallback?.controlsStyle == AVPlayerViewControlsStyle.none && fallback?.player?.isMuted == true && fallback?.player?.rate == 1
        }
        try await wait("No photo backing layer") { hasFullSizePhoto(in: root) }
        guard let view = descendants(root).first(where: { view in
            view.layer?.sublayers?.contains { $0.contentsGravity == .resizeAspect && $0.contents != nil } == true
                && view.bounds.width > 800
        }), let still = view.layer?.sublayers?.first(where: { $0.contentsGravity == .resizeAspect }),
            let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0),
            let scroll = NSEvent(cgEvent: wheel) else { throw LocalFailure("Missing photo or scroll fixture") }
        let start = still.bounds.width
        view.scrollWheel(with: scroll)
        try check(still.bounds.width > start, "Mouse wheel did not zoom the photo")

        func click(_ x: CGFloat, _ y: CGFloat) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
        }
        click(340, 350)
        try await Task.sleep(for: .milliseconds(150))
        try check(model.detail?.id == event.id, "Clicking the photo dismissed it")
        click(72, 80)
        try await wait("Backdrop did not dismiss gallery and stop playback") {
            model.detail == nil && !descendants(root).contains { ($0 as? AVPlayerView)?.player != nil }
        }
        print("PASS  silent paired motion, wheel zoom, hit testing and backdrop dismissal")
    }

    private static func verify(_ window: NSWindow) async throws {
        let model = PersonModel()
        for file in ["demo.mov", "demo.m4a"] {
            let time = await OriginalTime.read(Library.media.appendingPathComponent(file))
            try check(time?.date == SourceTime.parse("2024-02-29T01:05:00Z"), "Missing source date in \(file)")
            try check(abs((time?.duration ?? 0) - 2) < 0.1, "Missing duration in \(file)")
        }
        let missing = await OriginalTime.read(Library.media.appendingPathComponent("still.png"))
        try check(missing == nil, "Undated image used copy time")
        print("PASS  source date and duration for audio and video, undated image")
        let audio = try await fixture(model)
        let root = NSHostingView(rootView: POShell(m: model))
        window.contentView = root
        window.orderBack(nil)
        try await wait("POShell did not mount the gallery video") {
            player(in: root, file: "demo.mov") != nil
        }
        let first = player(in: root, file: "demo.mov")
        try check(window.attachedSheet == nil && first?.controlsStyle == .floating, "Unexpected video sheet")
        print("PASS  gallery overlay with a playable AVPlayerView")

        model.moveMedia(1)
        try await wait("Full-size bitmap not mounted or old movie still attached") {
            model.detail?.id == "media-photo" && first?.player == nil && hasFullSizePhoto(in: root)
        }
        model.moveMedia(-1)
        try await wait("Navigating back did not restore the movie") {
            model.detail?.id == "media-movie" && !hasFullSizePhoto(in: root)
                && player(in: root, file: "demo.mov") != nil
        }
        print("PASS  video → full-resolution bitmap → video in the same shell")

        model.detail = nil
        try await wait("Gallery did not release its player on close") {
            !descendants(root).contains { ($0 as? AVPlayerView)?.player != nil }
        }
        try await verifyLivePhoto(window, root, model)
        try await verifyCalendar(root, model)
        try await verifyHotKey()
        // Reuse the offscreen window for the original viewer without opening a system sheet.
        let original = NSHostingView(rootView: OriginalView(m: model, e: audio))
        window.contentView = original
        try await wait("Original audio player failed to mount") {
            player(in: original, file: audio.url!.lastPathComponent) != nil
        }
        print("PASS  original non-gallery audio player with ready silent track")
        for filename in ["demo.m4a", "demo.mov"] {
            let original = Library.media.appendingPathComponent(filename)
            let stored = try await model.local.save("", file: original, channel: "files",
                                                    originalTime: OriginalTime.read(original))
            guard let blob = stored.url, blob.pathExtension.isEmpty, blob != original else {
                throw LocalFailure("Missing managed media")
            }
            let playable = try await playbackAsset(blob, mime: stored.capture?.mimeType).load(.isPlayable)
            try check(playable, "Unplayable managed media")
            try await model.local.remove(stored.id)
            try check(!FileManager.default.fileExists(atPath: blob.path)
                      && FileManager.default.fileExists(atPath: original.path), "Managed media removal")
        }
        print("PASS  extensionless AAC and QuickTime blobs play without a second media file")
    }

    /// Exercise only this test process's Carbon handler. No keystrokes or system-wide events.
    private static func verifyHotKey() async throws {
        let handler=HotKeys()
        var invoked=false
        handler.invoke={invoked=true}
        var ref:EventRef?
        try check(CreateEvent(nil,OSType(kEventClassKeyboard),UInt32(kEventHotKeyPressed),0,0,&ref)==noErr,
                  "Could not create Carbon callback fixture")
        guard let ref else {throw LocalFailure("Missing local event")}
        defer {ReleaseEvent(ref)}
        var key = EventHotKeyID(signature:0x50534f53,id:1)
        try check(SetEventParameter(ref,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),
                  MemoryLayout<EventHotKeyID>.size,&key)==noErr,"Could not create local ID")
        try check(SendEventToEventTarget(ref,GetApplicationEventTarget())==noErr,"Callback not handled")
        try await wait("Hotkey callback dropped") {invoked}
        withExtendedLifetime(handler) {}
        print("PASS  process-local global shortcut callback")
    }

    private static func verifyCalendar(_ root: NSView, _ model: PersonModel) async throws {
        var entries = [Event]()
        for day in (1...31).reversed() {
            for slot in (0..<16).reversed() {
                entries.append(
                    media("p\(day)-\(slot)", String(format: "2024-03-%02dT%02d:25:00", day, slot), movie: false))
            }
        }
        model.timeline = TimelineWindow(entries)
        model.selected = entries[0].date
        try await Task.sleep(for: .milliseconds(300))
        for day in [6, 1, 20, 15, 30, 4] {
            if let scroll = descendants(root).compactMap({ $0 as? NSScrollView }).first,
                let doc = scroll.documentView
            {
                doc.scroll(NSPoint(x: 0, y: max(0, doc.bounds.height - 600)))
            }
            try await Task.sleep(for: .milliseconds(70))
            withAnimation(.easeInOut(duration: 0.18)) {
                model.choose(Dates.at(model.selected, day: day))
            }
            try await Task.sleep(for: .milliseconds(300))
            root.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(280))
        }
        print("PASS  repeated timeline date jumps after scrolling, 496 synthetic media events")
    }

    static func main() {
        DispatchQueue.global().asyncAfter(deadline: .now() + 26) {
            print("FAIL  window stopped responding")
            exit(1)
        }
        let folder = Bundle.main.executableURL!.deletingLastPathComponent()
        guard folder.lastPathComponent.hasPrefix("media."),
            folder.deletingLastPathComponent().lastPathComponent == ".build",
            Library.support.path == folder.appendingPathComponent("library").path,
            Library.media.path == folder.appendingPathComponent("media").path
        else {
            print("Refusing to run outside the isolated playback directory")
            exit(1)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(
            contentRect: NSRect(x: -8500, y: -8500, width: 1260, height: 820),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isExcludedFromWindowsMenu = true
        window.sharingType = .none
        Task { @MainActor in
            do {
                try await verify(window)
                window.orderOut(nil)
                app.terminate(nil)
            } catch {
                window.orderOut(nil)
                FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }
}
