import AVKit
import AppKit
import ImageIO
import Photos
import PhotosUI
import SwiftUI

/// One window session survives navigation. Only the content is replaced for each asset.
@MainActor
struct MediaViewer: View {
    @ObservedObject var m: PersonModel
    let event: Event
    @StateObject private var session = GallerySession()

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Button { m.detail = nil } label: {
                    POS.posTextMain.opacity(0.40).contentShape(Rectangle())
                }.buttonStyle(POSNavigationButton()).accessibilityLabel(String(localized: "返回时间线"))
                GalleryPresentation(m: m, event: event, session: session, size: geo.size)
                    .id(event.id + "-" + String(event.capture?.itemVersion ?? 0))
                if m.adjacentMedia(-1) != nil {
                    arrow(-1).frame(maxWidth: .infinity, alignment: .leading)
                }
                if m.adjacentMedia(1) != nil {
                    arrow(1).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }.frame(width: geo.size.width, height: geo.size.height)
        }
        .buttonStyle(.plain)
        .background(GalleryWindowProbe(session: session, model: m))
        .onAppear { if let w = m.mainWindow { session.attach(w, m) } }
        .onExitCommand { m.detail = nil }
        .ignoresSafeArea()
        .onDisappear { session.finish() }
    }

    private func arrow(_ step: Int) -> some View {
        POSIconButton(symbol: step < 0 ? "chevron.left" : "chevron.right",
                      label: step < 0 ? String(localized: "上一个") : String(localized: "下一个"), filled: true) {
            m.moveMedia(step)
        }.padding(.horizontal, POS.posSpace16)
    }
}

private struct GalleryPresentation: View {
    @ObservedObject var m: PersonModel
    let event: Event
    let session: GallerySession
    let size: CGSize
    @State private var metadata: GalleryDetails?

    var body: some View {
        let panelWidth: CGFloat = 260
        let height = max(1, size.height - 104)
        let width = max(1, size.width - panelWidth - 128)
        let ratio = metadata?.aspect ?? 1
        let fitted = CGSize(width: min(width, height * ratio), height: min(height, width / ratio))
        HStack(alignment: .top, spacing: POS.posSpace16) {
            if let metadata {
                GalleryContent(event: event, session: session, model: m)
                    .frame(width: fitted.width, height: fitted.height)
                    .foregroundStyle(event.isMovie ? Color.white : Color.ink)
                    .background(event.isMovie ? Color.black : POS.posSurfacePaper)
                    .clipShape(RoundedRectangle(cornerRadius: POS.posRadiusCard, style: .continuous))
                    .shadow(color: .black.opacity(0.16), radius: 18, y: 6)
                GalleryInspector(event: event, model: m, session: session, properties: metadata.rows)
                    .frame(width: panelWidth, height: min(height, CGFloat(262 + metadata.rows.count * 34)
                        + (event.mediaMatch == nil ? 0 : 104)
                        + (event.live.isEmpty ? 0 : 34) + (event.mediaNote.isEmpty && event.capture == nil ? 0 : 88)))
                    .background(POS.posSurfacePaper)
                    .contentShape(Rectangle()).posCanvas()
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: event.path) {
            guard let file = event.url else { metadata = GalleryDetails(); return }
            let result = await GalleryDetails.read(file, movie: event.isMovie, name: event.path, mime: event.capture?.mimeType)
            if !Task.isCancelled { metadata = result }
        }
    }
}

@MainActor
private final class GallerySession: ObservableObject {
    weak var photo: GalleryPhotoView?
    weak var player: AVPlayer?
    private weak var window: NSWindow?
    private weak var model: PersonModel?
    private var monitor: Any?

    func attach(_ host: NSWindow, _ model: PersonModel) {
        guard host !== window else { return }
        self.model = model
        window = host
        host.makeFirstResponder(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, let window = self.window, (event.window ?? NSApp.keyWindow) === window,
                window.attachedSheet == nil
            else { return event }
            guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return event }
            switch event.keyCode {
            case 53: self.model?.detail = nil
            case 123: self.model?.moveMedia(-1)
            case 124: self.model?.moveMedia(1)
            case 49:
                if let player = self.player {
                    if player.timeControlStatus == .paused { player.play() } else { player.pause() }
                } else {
                    self.photo?.playLive()
                }
            default:
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "+", "=": self.photo?.zoomBy(1.5)
                case "-": self.photo?.zoomBy(1 / 1.5)
                case "0": self.photo?.zoomBy(0)
                default: return event
                }
            }
            return nil
        }
    }

    func finish() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window = nil
        player?.pause()
        photo?.stopLive()
    }
}

private struct GalleryWindowProbe: NSViewRepresentable {
    let session: GallerySession
    let model: PersonModel
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            if let host = view?.window { session.attach(host, model) }
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

private struct GalleryContent: View {
    let event: Event
    let session: GallerySession
    let model: PersonModel
    @State private var failed = false
    @State private var ready = false
    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            if failed {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle").font(.title)
                    Text(event.isMovie ? String(localized: "无法播放这个视频") : String(localized: "无法显示这张照片"))
                    if !event.media {
                        Button(String(localized: "导出文件…")) { exportOriginal(event, model: model) }.buttonStyle(POSChoice())
                    } else if let url = event.url {
                        Button(String(localized: "在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            .buttonStyle(POSChoice())
                    }
                }
            } else {
                if event.isMovie {
                    if let player { GalleryMovieView(player: player) }
                } else {
                    GalleryPhoto(event: event, session: session) { success in
                        ready = success
                        failed = !success
                    }
                }
                if !ready { ProgressView().controlSize(.small).colorScheme(.dark) }
            }
        }
        .task {
            guard event.isMovie else { return }
            guard let url = event.url else {
                failed = true
                return
            }
            let asset = playbackAsset(url, mime: event.capture?.mimeType)
            let playable = try? await asset.load(.isPlayable)
            guard !Task.isCancelled else { return }
            guard playable == true else {
                failed = true
                return
            }
            let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            if let seconds = event.mediaMatch?.seconds {
                await p.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                             toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled else { return }
            }
            session.player = p
            player = p
            ready = true
            p.play()
        }
        .onDisappear {
            player?.pause()
            if session.player === player { session.player = nil }
        }
    }
}

private struct GalleryMovieView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = false
        view.showsSharingServiceButton = false
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
    static func dismantleNSView(_ view: AVPlayerView, coordinator: Void) {
        view.player?.pause()
        view.player = nil
    }
}

private struct GalleryPhoto: NSViewRepresentable {
    let event: Event
    let session: GallerySession
    let loaded: (Bool) -> Void
    func makeNSView(context: Context) -> GalleryPhotoView {
        let view = GalleryPhotoView()
        session.photo = view
        view.configure(event, loaded)
        return view
    }
    func updateNSView(_ view: GalleryPhotoView, context: Context) {}
    static func dismantleNSView(_ view: GalleryPhotoView, coordinator: Void) { view.tearDown() }
}

private actor GalleryDecode {
    static let shared = GalleryDecode()
    func image(_ url: URL, limit: Int) -> CGImage? {
        guard !Task.isCancelled,
            let source = CGImageSourceCreateWithURL(
                url as CFURL,
                [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
    }
}

/// Both playback layers use the very same geometry as the still, including its zoom and pan.
@MainActor
private final class GalleryPhotoView: NSView, PHLivePhotoViewDelegate {
    private let still = CALayer()
    private let highlights = PhotoHighlights()
    private var locating: Task<Void, Never>?
    private var photoURL: URL?
    private var movieURL: URL?
    private var liveView: PHLivePhotoView?
    private var fallback: AVPlayerView?
    private var fallbackReady: NSKeyValueObservation?
    private var nativeRequest: PHLivePhotoRequestID = PHLivePhotoRequestIDInvalid
    private var wantsPlayback = false
    private var loaded: ((Bool) -> Void)?
    private var bitmap = CGSize.zero
    private var scale: CGFloat = 1
    private var offset = CGPoint.zero
    private var decode: Task<Void, Never>?
    private var requestSize = 0
    private var fullResolution = false
    private var start: NSPoint = .zero
    private var baseOffset: NSPoint = .zero

    func configure(_ event: Event, _ loaded: @escaping (Bool) -> Void) {
        self.loaded = loaded
        wantsLayer = true
        layer?.masksToBounds = true
        still.contentsGravity = .resizeAspect
        still.minificationFilter = .trilinear
        layer?.addSublayer(still)
        highlights.show(event.mediaMatch?.highlights ?? [], on: still)
        photoURL = event.url
        if !event.live.isEmpty { movieURL = Library.url(event.live, under: Library.media) }
        guard photoURL != nil else {
            DispatchQueue.main.async { loaded(false) }
            return
        }
        // Older gallery caches and text supplied by the user can lack coordinates.
        // Locate those words on this image only, without changing the quoted source.
        if let url = photoURL, let match = event.mediaMatch, match.highlights.isEmpty, !match.ocrWords.isEmpty {
            locating = Task { [weak self] in
                guard !Task.isCancelled,
                      (try? await LocalStore.shared.currentMediaMatch(match, for: event.id)) == true else { return }
                let boxes = await PhotoRecognizer.shared.locate(match.ocrWords, in: url)
                guard !Task.isCancelled, !boxes.isEmpty,
                      (try? await LocalStore.shared.currentMediaMatch(match, for: event.id)) == true,
                      let self, self.photoURL == url else { return }
                self.highlights.show(boxes, on: self.still)
            }
        }
        needsLayout = true
    }

    private func sharpen(_ dimension: CGFloat) {
        guard let url = photoURL, !fullResolution else { return }
        let pixels = dimension * (window?.backingScaleFactor ?? 2)
        let target = min(8192, max(1280, Int(ceil(pixels / 512)) * 512))
        guard target > requestSize else { return }
        requestSize = target
        let first = bitmap == .zero
        decode?.cancel()
        decode = Task { [weak self] in
            if !first { try? await Task.sleep(for: .milliseconds(160)) }
            guard !Task.isCancelled else { return }
            let image = await GalleryDecode.shared.image(url, limit: target)
            guard let self, !Task.isCancelled else { return }
            guard let image else {
                if first { self.loaded?(false) }
                return
            }
            self.fullResolution = max(image.width, image.height) < target
            self.bitmap = CGSize(width: image.width, height: image.height)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.still.contents = image
            self.place()
            CATransaction.commit()
            self.loaded?(true)
            self.loaded = nil
            if first && self.movieURL != nil { self.playLive() }
        }
    }

    override func layout() {
        super.layout()
        place()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
    private func place() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        guard bitmap.width > 0 else {
            sharpen(max(bounds.width, bounds.height))
            return
        }
        let factor = scale * min(bounds.width / bitmap.width, bounds.height / bitmap.height)
        let w = bitmap.width * factor
        let h = bitmap.height * factor
        let dx = max(0, (w - bounds.width) / 2)
        let dy = max(0, (h - bounds.height) / 2)
        offset.x = max(-dx, min(dx, offset.x))
        offset.y = max(-dy, min(dy, offset.y))
        let rect = CGRect(
            x: bounds.midX + offset.x - w / 2, y: bounds.midY + offset.y - h / 2, width: w, height: h)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        still.frame = rect
        highlights.layout(on: still)
        liveView?.frame = rect
        fallback?.frame = rect
        CATransaction.commit()
        sharpen(max(w, h))
    }

    func zoomBy(_ factor: CGFloat, at anchor: NSPoint? = nil) {
        let point = anchor ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let next = min(12, max(1, scale * factor))
        let ratio = next / scale
        offset.x = offset.x * ratio + (point.x - bounds.midX) * (1 - ratio)
        offset.y = offset.y * ratio + (point.y - bounds.midY) * (1 - ratio)
        scale = next
        place()
        window?.invalidateCursorRects(for: self)
    }
    override func resetCursorRects() {
        if scale > 1 { addCursorRect(bounds, cursor: .openHand) }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
    override func magnify(with event: NSEvent) {
        zoomBy(1 + event.magnification, at: convert(event.locationInWindow, from: nil))
    }
    override func smartMagnify(with event: NSEvent) {
        zoomBy(scale > 1 ? 0 : 2.5, at: convert(event.locationInWindow, from: nil))
    }
    override func scrollWheel(with event: NSEvent) {
        if !event.hasPreciseScrollingDeltas || event.modifierFlags.contains(.command) {
            let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.009 : 0.13)
            zoomBy(exp(min(0.6, max(-0.6, delta))), at: convert(event.locationInWindow, from: nil))
        } else if scale > 1 {
            offset.x += event.scrollingDeltaX
            offset.y -= event.scrollingDeltaY
            place()
        }
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            smartMagnify(with: event)
            return
        }
        start = event.locationInWindow
        baseOffset = offset
    }
    override func mouseDragged(with event: NSEvent) {
        let dx = event.locationInWindow.x - start.x
        let dy = event.locationInWindow.y - start.y
        if scale > 1 {
            NSCursor.closedHand.set()
            offset = NSPoint(x: baseOffset.x + dx, y: baseOffset.y + dy)
            place()
        }
    }
    override func mouseUp(with event: NSEvent) {
        if scale > 1 { NSCursor.openHand.set() }
    }

    func playLive() {
        guard let movieURL, let photoURL else { return }
        wantsPlayback = true
        if let liveView {
            liveView.alphaValue = 1
            liveView.startPlayback(with: .full)
        } else if fallback != nil {
            startFallback(movieURL)
        } else if nativeRequest == PHLivePhotoRequestIDInvalid {
            nativeRequest = PHLivePhoto.request(
                withResourceFileURLs: [photoURL, movieURL], placeholderImage: nil,
                targetSize: .zero, contentMode: .aspectFit
            ) { [weak self] result, info in
                guard let self, self.photoURL != nil, info[PHLivePhotoInfoCancelledKey] as? Bool != true,
                    info[PHLivePhotoInfoIsDegradedKey] as? Bool != true
                else { return }
                self.nativeRequest = PHLivePhotoRequestIDInvalid
                guard let result else {
                    if self.wantsPlayback { self.startFallback(movieURL) }
                    return
                }
                let view = PHLivePhotoView(frame: self.still.frame)
                view.contentMode = .aspectFit
                view.isMuted = true
                view.livePhoto = result
                view.delegate = self
                view.alphaValue = 0
                self.addSubview(view)
                view.livePhotoBadgeView?.isHidden = true
                self.liveView = view
                if self.wantsPlayback { self.playLive() }
            }
        }
    }
    func stopLive() {
        wantsPlayback = false
        liveView?.stopPlayback()
        fallback?.player?.pause()
        fadeToStill()
    }
    func livePhotoView(
        _ livePhotoView: PHLivePhotoView, didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle
    ) {
        wantsPlayback = false
        fadeToStill()
    }
    private func fadeToStill() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            liveView?.animator().alphaValue = 0
            fallback?.animator().alphaValue = 0
        }
    }
    private func startFallback(_ file: URL) {
        if fallback == nil {
            let view = AVPlayerView(frame: still.frame)
            view.controlsStyle = .none
            view.videoGravity = .resizeAspectFill
            view.alphaValue = 0
            let player = AVPlayer(url: file)
            player.isMuted = true
            view.player = player
            fallback = view
            addSubview(view)
            // Keep the still visible until the paired video has rendered a first frame.
            fallbackReady = view.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async {
                    guard let self, self.wantsPlayback, self.fallback?.isReadyForDisplay == true else { return }
                    self.fallback?.animator().alphaValue = 1
                }
            }
            NotificationCenter.default.addObserver(
                self, selector: #selector(movieEnded),
                name: AVPlayerItem.didPlayToEndTimeNotification, object: view.player?.currentItem)
            NotificationCenter.default.addObserver(
                self, selector: #selector(movieEnded),
                name: AVPlayerItem.failedToPlayToEndTimeNotification, object: view.player?.currentItem)
        }
        fallback?.player?.seek(to: .zero)
        fallback?.player?.play()
        if fallback?.isReadyForDisplay == true { fallback?.animator().alphaValue = 1 }
    }
    @objc private func movieEnded(_ note: Notification) { stopLive() }

    func tearDown() {
        decode?.cancel()
        locating?.cancel()
        wantsPlayback = false
        photoURL = nil
        movieURL = nil
        fallbackReady = nil
        if nativeRequest != PHLivePhotoRequestIDInvalid { PHLivePhoto.cancelRequest(withRequestID: nativeRequest) }
        NotificationCenter.default.removeObserver(self)
        liveView?.delegate = nil
        liveView?.stopPlayback()
        liveView?.livePhoto = nil
        fallback?.player?.pause()
        fallback?.player = nil
        still.contents = nil
        loaded = nil
    }
}

private struct GalleryDatum: Identifiable, Sendable {
    let id: String
    let value: String

}

private struct GalleryDetails: Sendable {
    var aspect: CGFloat = 1
    var rows: [GalleryDatum] = []

    // Use the display orientation for both the panel and the hit area of the floating photo.
    static func read(_ file: URL, movie: Bool, name: String, mime: String?) async -> GalleryDetails {
        var result = GalleryDetails()
        func add(_ label: String, _ text: String?) {
            if let text, !text.isEmpty { result.rows.append(GalleryDatum(id: label, value: text)) }
        }
        add(String(localized: "格式"), (name as NSString).pathExtension.uppercased())
        if let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            add(String(localized: "文件大小"), ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        }
        if movie {
            let asset = playbackAsset(file, mime: mime)
            if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds >= 0 {
                let total = Int(seconds.rounded())
                add(String(localized: "时长"), String(format: "%d:%02d", total / 60, total % 60))
            }
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
                let dimensions = try? await track.load(.naturalSize),
                let rotation = try? await track.load(.preferredTransform)
            {
                let size = dimensions.applying(rotation)
                if abs(size.width) > 0 && abs(size.height) > 0 { result.aspect = abs(size.width / size.height) }
                add(String(localized: "尺寸"), "\(Int(abs(size.width))) × \(Int(abs(size.height)))")
                if let fps = try? await track.load(.nominalFrameRate), fps > 0 {
                    add(String(localized: "帧率"), String(format: "%.2f fps", fps))
                }
            }
        } else if let source = CGImageSourceCreateWithURL(
            file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        {
            if let w = props[kCGImagePropertyPixelWidth] as? Int,
                let h = props[kCGImagePropertyPixelHeight] as? Int
            {
                let rotated = (props[kCGImagePropertyOrientation] as? Int ?? 1) > 4
                if w > 0 && h > 0 { result.aspect = rotated ? CGFloat(h) / CGFloat(w) : CGFloat(w) / CGFloat(h) }
                add(String(localized: "尺寸"), rotated ? "\(h) × \(w)" : "\(w) × \(h)")
            }
            let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
            if let captured = exif?[kCGImagePropertyExifDateTimeOriginal] as? String, captured.count == 19 {
                add(
                    String(localized: "拍摄时间"),
                    captured.prefix(10).replacingOccurrences(of: ":", with: "-") + String(captured.dropFirst(10)))
            }
            add(String(localized: "相机"), tiff?[kCGImagePropertyTIFFModel] as? String)
            add(String(localized: "镜头"), exif?[kCGImagePropertyExifLensModel] as? String)
            if let aperture = exif?[kCGImagePropertyExifFNumber] as? NSNumber {
                add(String(localized: "光圈"), "ƒ/" + aperture.stringValue)
            }
            if let focal = exif?[kCGImagePropertyExifFocalLength] as? NSNumber {
                add(String(localized: "焦距"), String(format: "%.1f mm", focal.doubleValue))
            }
            if let iso = exif?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber] {
                add("ISO", iso.first?.stringValue)
            }
            if let time = exif?[kCGImagePropertyExifExposureTime] as? Double, time > 0 {
                let exposure = time < 0.5 ? String(format: "1/%.0f", 1 / time) : String(time)
                add(String(localized: "曝光时间"), String(localized: "\(exposure) 秒"))
            }
        }
        return result
    }
}

private struct GalleryInspector: View {
    let event: Event
    let model: PersonModel
    let session: GallerySession
    let properties: [GalleryDatum]
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            HStack(spacing: POS.posSpace8) {
                Text(event.displayTitle).font(.posTitle).lineLimit(2).truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                RecordActions(m: model, event: event)
            }
            Rule()
            ScrollView {
                VStack(alignment: .leading, spacing: POS.posSpace16) {
                    if let match = event.mediaMatch {
                        VStack(alignment: .leading, spacing: 6) {
                            if let seconds = match.seconds {
                                Button {
                                    session.player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                                                         toleranceBefore: .zero, toleranceAfter: .zero)
                                    session.player?.play()
                                } label: {
                                    Label(match.heading, systemImage: "play.circle").foregroundStyle(Color.iris)
                                }.help(String(localized: "从匹配处播放"))
                            } else {
                                Text(match.heading).foregroundStyle(POS.posTextMuted)
                            }
                            Text(OriginalPassage.marked(match.excerpt, query: model.searchTerm))
                                .textSelection(.enabled)
                        }
                        Rule()
                    }
                    row(event.timeSource.isEmpty ? String(localized: "时间") : event.displayTimeSource, event.dated ? event.day + "  " + event.clock : "—")
                    row(String(localized: "来源"), event.displaySource)
                    if event.isImage, event.kind == .file {
                        MediaEvidenceControls(model: model, event: event)
                    }
                    if !event.live.isEmpty { row(String(localized: "类型"), String(localized: "实况照片")) }
                    if event.media, let name = event.url?.lastPathComponent, name != event.title {
                        row(String(localized: "文件名"), name)
                    }
                    ForEach(properties) { pair in row(pair.id, pair.value) }
                    let note = event.capture?.note ?? event.mediaNote
                    if !note.isEmpty { row(String(localized: "备注"), note) }
                    if let text = event.capture?.text, !text.isEmpty {
                        Rule()
                        Text(text).textSelection(.enabled).lineSpacing(5)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
            Rule()
            HStack(spacing: POS.posSpace8) {
                Button(String(localized: "查看当天")) {
                    model.route(.timeline)
                    model.endSearch()
                    model.category = .all
                    model.choose(event.date)
                }.buttonStyle(POSChoice()).disabled(!event.dated)
                Spacer()
                if !event.media {
                    POSIconButton(symbol: "square.and.arrow.up", label: String(localized: "导出文件")) { exportOriginal(event, model: model) }
                } else if let file = event.url {
                    POSIconButton(symbol: "folder", label: String(localized: "在访达中显示")) {
                        NSWorkspace.shared.activateFileViewerSelecting([file])
                    }
                    POSIconButton(symbol: copied ? "checkmark" : "doc.on.doc", label: String(localized: "复制文件")) {
                        let board = NSPasteboard.general
                        board.clearContents()
                        copied = board.writeObjects([file as NSURL])
                    }
                }
            }
        }.font(.posBody).foregroundStyle(POS.posTextMain).padding(POS.posSpace20)
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: POS.posSpace12) {
            Text(key).foregroundStyle(POS.posTextMuted).frame(width: 54, alignment: .leading)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
