// Private offline helper. The stdin row number only lives while a scan runs.
// No face descriptors, images, recognized text, or bounding boxes leave Vision.
import Foundation
import AVFoundation
import ImageIO
import Vision

struct Input: Decodable {
    let n: Int
    let path: String
    let video: Bool
    let frame: Double?
}

func smallFrame(_ row: Input) -> CGImage? {
    let url = URL(fileURLWithPath: row.path)
    let side = 512
    if row.video {
        let asset = AVURLAsset(url: url)
        let grab = AVAssetImageGenerator(asset: asset)
        grab.appliesPreferredTrackTransform = true
        grab.maximumSize = CGSize(width: side, height: side)
        let seconds = row.frame ?? min(3, max(0, asset.duration.seconds / 2))
        return try? grab.copyCGImage(at: CMTime(seconds: seconds, preferredTimescale: 600), actualTime: nil)
    }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: side
    ] as CFDictionary)
}

// Report GPS presence only. Coordinates never leave this function.
func hasLocation(_ row: Input) -> Bool {
    let url = URL(fileURLWithPath: row.path)
    if row.video {
        let asset = AVURLAsset(url: url)
        let data = AVMetadataItem.metadataItems(from: asset.commonMetadata, withKey: AVMetadataKey.commonKeyLocation, keySpace: .common)
        return data.contains { !($0.stringValue ?? "").isEmpty }
    }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String:Any],
          let gps = props[kCGImagePropertyGPSDictionary as String] as? [String:Any] else { return false }
    return gps[kCGImagePropertyGPSLatitude as String] != nil && gps[kCGImagePropertyGPSLongitude as String] != nil
}

func process(_ row: Input) -> String {
    guard let frame = smallFrame(row) else { return "-1" }
    let request = VNDetectFaceRectanglesRequest()
    request.preferBackgroundProcessing = true
    do {
        try VNImageRequestHandler(cgImage: frame).perform([request])
    } catch { return "-2" }
    return String(request.results?.count ?? 0)
}

@main struct LocalAnalysis {
    static func main() {
        let pool = OperationQueue()
        pool.maxConcurrentOperationCount = 3
        pool.qualityOfService = .utility
        let pending = DispatchSemaphore(value: 9)
        let lock = NSLock()
        while let line = readLine() {
            guard let row = try? JSONDecoder().decode(Input.self, from: Data(line.utf8)) else { exit(2) }
            pending.wait()
            pool.addOperation {
                defer { pending.signal() }
                autoreleasepool {
                    let result = process(row) + (hasLocation(row) ? "\t1" : "\t0")
                    lock.lock()
                    FileHandle.standardOutput.write(Data("\(row.n)\t\(result)\n".utf8))
                    lock.unlock()
                }
            }
        }
        pool.waitUntilAllOperationsAreFinished()
    }
}
