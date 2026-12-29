import AVFoundation
import ImageIO

/// The tile crops to fill. A landscape still needs enough pixels on its short side
/// even though ImageIO's limit applies to its long side.
struct ThumbnailSize: Hashable, Sendable {
    let limit: Int
    let fill: Int

    init(limit: Int, edge: CGFloat? = nil, scale: CGFloat = 1) {
        self.limit = limit
        // Quantize resize events so a drag does not produce a new decode at every point.
        let pixels = min(CGFloat(limit), max(1, (edge ?? 0) * scale))
        fill = edge == nil ? limit : min(limit, Int(ceil(pixels / 32)) * 32)
    }

    func maxPixels(for source: CGImageSource) -> Int {
        guard fill < limit,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return limit }
        let ratio = Double(max(width, height)) / Double(min(width, height))
        return Int(min(Double(limit), ceil(Double(fill) * ratio)))
    }
}

/// Stills decode serially on the actor. AVFoundation suspends while producing a
/// frame, so only two movies may be active and cancelled waiters leave promptly.
actor ThumbPool {
    static let shared = ThumbPool()
    private var availableDecoders = 2
    private var nextTicket = 0
    private var firstTicket = 0
    private var waiting = [Int: CheckedContinuation<Bool, Never>]()
    private let cache = NSCache<NSString, CGImage>()

    init() {
        cache.totalCostLimit = 38 * 1024 * 1024
        cache.countLimit = 240
    }

    private func acquireDecoder() async -> Bool {
        if availableDecoders > 0 {
            availableDecoders -= 1
            return true
        }
        let ticket = nextTicket
        nextTicket += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: false) }
                else { waiting[ticket] = continuation }
            }
        } onCancel: {
            Task { await self.cancel(ticket) }
        }
    }

    private func cancel(_ ticket: Int) {
        waiting.removeValue(forKey: ticket)?.resume(returning: false)
    }

    private func releaseDecoder() {
        while firstTicket < nextTicket {
            let ticket = firstTicket
            firstTicket += 1
            if let next = waiting.removeValue(forKey: ticket) {
                next.resume(returning: true)
                return
            }
        }
        availableDecoders += 1
    }

    // Resolve access on each appearance. An imported file can disappear or be
    // replaced at the same path while its old thumbnail remains in memory.
    private func fileIdentity(_ url: URL) -> String? {
        var file = stat()
        guard url.isFileURL, lstat(url.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG,
              access(url.path, R_OK) == 0 else { return nil }
        let changed = file.st_ctimespec
        return "\(file.st_dev):\(file.st_ino):\(changed.tv_sec):\(changed.tv_nsec)"
    }

    func load(_ url: URL, size: ThumbnailSize, movie: Bool = false, mime: String? = nil, seconds: Double? = nil) async -> CGImage? {
        guard !Task.isCancelled, let identity = fileIdentity(url) else { return nil }
        let format = movie ? "movie:\(mime ?? "")" : "image:\(size.fill)"
        let key = "\(seconds ?? 0):\(identity):\(size.limit):\(format)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let result: CGImage?
        if movie {
            guard await acquireDecoder() else { return nil }
            defer { releaseDecoder() }
            guard !Task.isCancelled, fileIdentity(url) == identity else { return nil }
            if let cached = cache.object(forKey: key) { return cached }
            let generator = AVAssetImageGenerator(asset: playbackAsset(url, mime: mime))
            if seconds != nil {
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
            }
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: size.limit, height: size.limit)
            result = await withTaskCancellationHandler {
                try? await generator.image(at: CMTime(seconds: seconds ?? 0, preferredTimescale: 600)).image
            } onCancel: {
                generator.cancelAllCGImageGeneration()
            }
        } else {
            result = autoreleasepool { Self.still(url, size: size) }
        }
        guard !Task.isCancelled, let image = result, fileIdentity(url) == identity else { return nil }
        if size.limit <= 512 {
            cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        }
        return image
    }

    private static func still(_ url: URL, size: ThumbnailSize) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(
            url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary
        ), !Task.isCancelled else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: size.maxPixels(for: source),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}
