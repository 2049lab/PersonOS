import AVFoundation
import Foundation
import ImageIO
import Vision

private struct Media: Decodable {
    let id, path: String
    let video: Bool
    let seconds: Double?
}
private struct Passage: Encodable {
    let text, kind: String
    let seconds: Double?
}

private struct Result: Encodable {
    let id, text: String
    let labels: [String]
    let frame: Double?
    let readable: Bool
    var passages: [Passage] = []
}

private func recognize(_ image: CGImage, id: String, time: Double?) -> Result {
    let ocr = VNRecognizeTextRequest()
    ocr.recognitionLevel = .accurate
    ocr.recognitionLanguages = ["zh-Hans", "en-US"]
    ocr.usesLanguageCorrection = false
    ocr.minimumTextHeight = 0.011
    let scene = VNClassifyImageRequest()
    do {
        try VNImageRequestHandler(cgImage: image).perform([ocr, scene])
        let text = (ocr.results ?? []).compactMap { line -> String? in
            guard let best = line.topCandidates(1).first, best.confidence >= 0.5 else { return nil }
            return best.string
        }.joined(separator: "\n")
        let tags = (scene.results ?? []).filter { $0.confidence >= 0.65 }.prefix(4).map(\.identifier)
        return Result(id: id, text: text, labels: tags, frame: time, readable: true)
    } catch {
        return Result(id: id, text: "", labels: [], frame: time, readable: false)
    }
}

// Only inspect embedded 3GPP timed text. The two-byte length excludes styling atoms.
private func subtitles(_ asset: AVURLAsset, duration: Double) -> [Passage] {
    let tracks = asset.tracks(withMediaType: .subtitle) + asset.tracks(withMediaType: .text)
    guard let track = tracks.first(where: {
        ($0.formatDescriptions as? [CMFormatDescription])?.contains {
            CMFormatDescriptionGetMediaSubType($0) == kCMSubtitleFormatType_3GText
        } == true
    }), let reader = try? AVAssetReader(asset: asset) else { return [] }
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    guard reader.canAdd(output) else { return [] }
    reader.add(output)
    guard reader.startReading() else { return [] }
    defer { reader.cancelReading() }
    var passages: [Passage] = []
    var budget = 256 * 1024
    for _ in 0..<4096 {
        guard budget > 0, let sample = output.copyNextSampleBuffer() else { break }
        let seconds = sample.presentationTimeStamp.seconds
        guard seconds >= 0, seconds < duration, let data = sample.dataBuffer,
              (3...65536).contains(data.dataLength) else { continue }
        var bytes = [UInt8](repeating: 0, count: data.dataLength)
        guard CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: bytes.count,
                                         destination: &bytes) == noErr else { continue }
        let length = Int(bytes[0]) * 256 + Int(bytes[1])
        guard length > 0, length <= min(budget, bytes.count - 2) else { continue }
        let body = bytes[2..<(length + 2)]
        let utf16 = body.starts(with: [0xfe, 0xff]) || body.starts(with: [0xff, 0xfe])
        guard let text = String(bytes: body, encoding: utf16 ? .utf16 : .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
        passages.append(Passage(text: text, kind: "subtitle", seconds: seconds))
        budget -= length
    }
    return passages
}

private func extract(_ input: Media) -> Result {
    let url = URL(fileURLWithPath: input.path)
    let unavailable = Result(id: input.id, text: "", labels: [], frame: nil, readable: false)
    let size = 1440
    guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
        return unavailable
    }
    if !input.video {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size
              ] as CFDictionary) else { return unavailable }
        var value = recognize(image, id: input.id, time: nil)
        if !value.text.isEmpty { value.passages = [Passage(text: value.text, kind: "ocr", seconds: nil)] }
        return value
    }

    let asset = AVURLAsset(url: url, options: [
        AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
    ])
    let duration = asset.duration.seconds
    guard duration.isFinite, duration > 0 else { return unavailable }
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: size, height: size)
    generator.requestedTimeToleranceBefore = CMTime(seconds: 0.08, preferredTimescale: 600)
    generator.requestedTimeToleranceAfter = CMTime(seconds: 0.04, preferredTimescale: 600)

    // Preserve an explicit production probe as a single frame. For a new library video,
    // retain one primary frame for story citations and bounded additional OCR for search.
    var times = [input.seconds ?? min(3, duration / 2)]
    if input.seconds == nil && duration >= 1 {
        for t in [0, duration / 3, 2 * duration / 3, duration - 0.25]
            where times.allSatisfy({ abs($0 - t) >= 0.4 }) {
            times.append(t)
        }
    }
    var primary = unavailable
    var passages: [Passage] = []
    var seen = Set<String>()
    for time in times where time.isFinite && time >= 0 && time <= duration {
        autoreleasepool {
            var actual = CMTime.invalid
            guard let image = try? generator.copyCGImage(
                at: CMTime(seconds: time, preferredTimescale: 600), actualTime: &actual
            ), actual.seconds.isFinite, actual.seconds >= 0 else { return }
            let frame = recognize(image, id: input.id, time: actual.seconds)
            if !primary.readable { primary = frame }
            guard input.seconds == nil else { return }
            for (kind, text) in [("ocr", frame.text), ("scene", frame.labels.joined(separator: " "))] {
                if !text.isEmpty && seen.insert(kind + ":" + text).inserted {
                    passages.append(Passage(text: text, kind: kind, seconds: actual.seconds))
                }
            }
        }
    }
    if input.seconds == nil { passages += subtitles(asset, duration: duration) }
    primary.passages = passages
    return primary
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
