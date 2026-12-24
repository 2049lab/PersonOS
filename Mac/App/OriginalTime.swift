import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Read metadata from the original before copying it. The attachment's filesystem dates
/// describe the copy and are never used as recording dates.
struct OriginalTime: Sendable {
    let date: Date
    let label: String
    var duration: Double?

    static func read(_ file: URL) async -> OriginalTime? {
        let type = UTType(filenameExtension: file.pathExtension)
        if type?.conforms(to: .image) == true {
            guard let image = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                  let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
                  let time = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
            let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String ?? ""
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss" + (offset.isEmpty ? "" : "XXXXX")
            guard let date = formatter.date(from: time + offset) else { return nil }
            return OriginalTime(date: date, label: "拍摄时间")
        }
        if type?.conforms(to: .audio) == true || type?.conforms(to: .movie) == true {
            let asset = AVURLAsset(url: file)
            guard let metadata = try? await asset.load(.creationDate),
                  let date = try? await metadata.load(.dateValue), date.timeIntervalSince1970 > 0 else { return nil }
            let seconds = try? await asset.load(.duration).seconds
            return OriginalTime(date: date, label: "媒体创建", duration: seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
        }
        guard let date = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate else { return nil }
        return OriginalTime(date: date, label: "文件创建")
    }
}

// A Kristal Blob has no extension. Pass its original media type to AVFoundation.
func playbackAsset(_ url: URL, mime: String?) -> AVURLAsset {
    guard let mime, mime.hasPrefix("audio/") || mime.hasPrefix("video/") else { return AVURLAsset(url: url) }
    return AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: mime])
}
