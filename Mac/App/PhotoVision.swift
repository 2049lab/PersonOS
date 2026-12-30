import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Coordinates refer to the upright image, with Vision's lower-left origin.
struct PhotoLine: Codable, Sendable {
    let text: String
    let box: [Double]

    var rect: CGRect? {
        guard box.count == 4, box.allSatisfy(\.isFinite), box[2] > 0, box[3] > 0 else { return nil }
        let rect = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return rect.isEmpty ? nil : rect
    }

    static func highlights(_ json: String, words: [String]) -> [CGRect] {
        guard !json.isEmpty, let lines = try? JSONDecoder().decode([PhotoLine].self, from: Data(json.utf8))
        else { return [] }
        return highlights(lines, words: words)
    }

    static func highlights(_ lines: [PhotoLine], words: [String]) -> [CGRect] {
        return Array(lines.lazy.filter { line in
            words.contains { line.text.range(of: $0, options: .caseInsensitive) != nil }
        }.compactMap(\.rect).prefix(80))
    }
}

struct PhotoPassage: Codable, Sendable {
    let kind: String
    let text: String
    var lines: [PhotoLine]?
}

/// Shared by the offline gallery helper and local file imports. Never needs a model account.
struct PhotoVision: Sendable {
    let readable: Bool
    let lines: [PhotoLine]
    let labels: [String]
    let color: String?
    let caption: String?

    var text: String { lines.map(\.text).joined(separator: "\n") }
    var passages: [PhotoPassage] {
        var values = [PhotoPassage]()
        if !lines.isEmpty { values.append(PhotoPassage(kind: "ocr", text: text, lines: lines)) }
        if let caption { values.append(PhotoPassage(kind: "description", text: caption)) }
        for label in labels {
            // Form display and search text only for classes actually returned by Vision.
            let name = label.replacingOccurrences(of: "_", with: " ")
            let chinese = Self.translations[label].map { " " + $0 } ?? ""
            values.append(PhotoPassage(kind: "scene", text: name + chinese))
        }
        if let color { values.append(PhotoPassage(kind: "color", text: color)) }
        return values
    }

    private static let translations = [
        "traffic_light": "红绿灯 交通信号灯", "clock": "时钟", "flower": "花", "tree": "树",
        "forest": "森林", "mountain": "山", "beach": "海滩", "ocean": "海洋", "lake": "湖",
        "sky": "天空", "sunset": "日落", "snow": "雪", "cat": "猫", "dog": "狗", "bird": "鸟",
        "food": "食物", "coffee": "咖啡", "car": "汽车", "bicycle": "自行车", "train": "火车",
        "building": "建筑", "bridge": "桥", "computer": "电脑", "keyboard": "键盘", "book": "书",
        "receipt": "收据", "document": "文档", "screenshot": "截图"
    ]

    static func read(_ url: URL) -> PhotoVision {
        let empty = PhotoVision(readable: false, lines: [], labels: [], color: nil, caption: nil)
        guard url.isFileURL, !Task.isCancelled,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2560,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return empty }
        var caption: String?
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
            let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            for case let value as String in [iptc?[kCGImagePropertyIPTCCaptionAbstract],
                                             tiff?[kCGImagePropertyTIFFImageDescription]] {
                let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty, !clean.contains("\0") {
                    caption = String(clean.prefix(8192))
                    break
                }
            }
        }
        let ocr = VNRecognizeTextRequest()
        ocr.recognitionLevel = .accurate
        ocr.recognitionLanguages = ["zh-Hans", "en-US"]
        ocr.usesLanguageCorrection = false
        ocr.minimumTextHeight = 0.006
        let handler = VNImageRequestHandler(cgImage: image)
        let readable: Bool
        do {
            try handler.perform([ocr])
            readable = true
        } catch { readable = false }
        let lines = (ocr.results ?? []).prefix(1000).compactMap { line -> PhotoLine? in
            guard let best = line.topCandidates(1).first, best.confidence >= 0.5,
                  !best.string.contains("\0"), !best.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            let r = line.boundingBox
            return PhotoLine(text: best.string, box: [r.minX, r.minY, r.width, r.height])
        }
        // A classifier failure must not erase OCR, and a class is never a generated caption.
        let scene = VNClassifyImageRequest()
        if !Task.isCancelled { try? handler.perform([scene]) }
        let labels = (scene.results ?? []).filter { $0.confidence >= 0.65 }.prefix(5).map(\.identifier)
        return PhotoVision(readable: readable, lines: lines, labels: labels,
                           color: dominantColor(image), caption: caption)
    }

    /// A coarse pixel measurement also works for drawings with no recognized class or words.
    private static func dominantColor(_ image: CGImage) -> String? {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        return pixels.withUnsafeMutableBytes { bytes -> String? in
            guard let ctx = CGContext(data: bytes.baseAddress, width: side, height: side,
                bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            var bins = [Int](repeating: 0, count: 9)
            for i in stride(from: 0, to: bytes.count, by: 4) where bytes[i + 3] >= 200 {
                let r = Double(bytes[i]), g = Double(bytes[i+1]), b = Double(bytes[i+2])
                let high = max(r, g, b), delta = high - min(r, g, b)
                if high < 45 { bins[6] += 1 }
                else if delta < 0.18 * high { bins[high > 215 ? 7 : 8] += 1 }
                else {
                    let hue = high == r ? (g - b) / delta : (high == g ? 2 + (b - r) / delta : 4 + (r - g) / delta)
                    bins[(Int(hue.rounded()) + 6) % 6] += 1
                }
            }
            guard let index = bins.indices.max(by: { bins[$0] < bins[$1] }), bins[index] > side * side / 2
            else { return nil }
            return ["红色 red", "黄色 yellow", "绿色 green", "青色 cyan", "蓝色 blue",
                    "紫红色 magenta", "黑色 black", "白色 white", "灰色 gray"][index]
        }
    }
}
