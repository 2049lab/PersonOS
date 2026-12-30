import AVFoundation
import Foundation
import ImageIO
import Vision

private struct Media: Decodable {
    let id, path: String
    let video: Bool
    let seconds: Double?
}
private struct Result: Encodable {
    let id, text: String
    let labels: [String]
    let frame: Double?
    let readable: Bool
    var description: String?
}

private func extract(_ input: Media) -> Result {
    let url = URL(fileURLWithPath: input.path)
    var time: Double?
    var caption: String?
    let image: CGImage?
    let size = input.seconds == nil ? 880 : 1440
    if input.video {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: size, height: size)
        var got = CMTime.zero
        let seconds = input.seconds ?? min(3, max(0, asset.duration.seconds / 2))
        if input.seconds != nil {
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.08, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.04, preferredTimescale: 600)
        }
        image = try? generator.copyCGImage(at: CMTime(seconds: seconds, preferredTimescale: 600), actualTime: &got)
        if got.seconds.isFinite { time = got.seconds }
    } else if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
        // Preserve an existing caption even when Vision cannot read any text.
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
            let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            for case let value as String in [iptc?[kCGImagePropertyIPTCCaptionAbstract],
                                             tiff?[kCGImagePropertyTIFFImageDescription]] {
                let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty, !text.contains("\0") {
                    caption = String(text.prefix(8_192))
                    break
                }
            }
        }
        image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size
        ] as CFDictionary)
    } else { image = nil }
    guard let image else { return Result(id: input.id, text: "", labels: [], frame: time, readable: false, description: caption) }
    let ocr = VNRecognizeTextRequest()
    ocr.recognitionLevel = .accurate
    ocr.recognitionLanguages = ["zh-Hans", "en-US"]
    ocr.usesLanguageCorrection = false
    ocr.minimumTextHeight = input.seconds == nil ? 0.018 : 0.011
    let scene = VNClassifyImageRequest()
    do {
        try VNImageRequestHandler(cgImage: image).perform([ocr, scene])
        let text = (ocr.results ?? []).compactMap { line -> String? in
            guard let best = line.topCandidates(1).first, best.confidence >= 0.5 else { return nil }
            return best.string
        }.joined(separator: "\n")
        let tags = (scene.results ?? []).filter { $0.confidence >= 0.65 }.prefix(4).map(\.identifier)
        return Result(id: input.id, text: text, labels: tags, frame: time, readable: true, description: caption)
    } catch {
        return Result(id: input.id, text: "", labels: [], frame: time, readable: false, description: caption)
    }
}

@main
private enum StoryVision {
    static func main() throws {
        if CommandLine.arguments.dropFirst().first == "--terms" {
            try extractTerms()
            return
        }

        let pool = OperationQueue()
        pool.maxConcurrentOperationCount = 3
        let pending = DispatchSemaphore(value: 9)
        let writer = NSLock()
        while let line = readLine() {
            guard let input = try? JSONDecoder().decode(Media.self, from: Data(line.utf8)) else { exit(2) }
            pending.wait()
            pool.addOperation {
                defer { pending.signal() }
                autoreleasepool {
                    guard var data = try? JSONEncoder().encode(extract(input)) else { exit(3) }
                    data.append(10)
                    writer.lock()
                    FileHandle.standardOutput.write(data)
                    writer.unlock()
                }
            }
        }
        pool.waitUntilAllOperationsAreFinished()
    }
}
