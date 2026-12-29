import Foundation
import ImageIO
import UniformTypeIdentifiers

// Standalone. Compile alongside Mac/App/{OriginalTime,MediaThumbnail}.swift.
@main
enum MediaPerformanceCheck {
    private static func jpeg(_ width: Int, _ height: Int) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.3, green: 0.5, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = NSMutableData()
        let destination = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return bytes as Data
    }

    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let photo = folder.appendingPathComponent("photo.jpg")
        let original = jpeg(2048, 1536)
        try original.write(to: photo)

        let pool = ThumbPool()
        let full = ThumbnailSize(limit: 512)
        let tile = ThumbnailSize(limit: 512, edge: 112, scale: 2)
        let baseline = await pool.load(photo, size: full)!
        let preview = await pool.load(photo, size: tile)!
        let cached = await pool.load(photo, size: ThumbnailSize(limit: 512, edge: 110, scale: 2))
        precondition(cached === preview, "Changing dimensions within a size bucket must reuse the bitmap")
        precondition(baseline.width == 512 && preview.width < 310 && preview.height >= 224)
        let large = await pool.load(photo, size: ThumbnailSize(limit: 2048))!
        precondition(large.width == 2048, "Detail must not reuse a lower-resolution image")

        try jpeg(640, 1920).write(to: photo, options: .atomic)
        let replaced = await pool.load(photo, size: tile)!
        precondition(replaced.height == 512 && replaced.width < 180, "Changed file or aspect ratio was ignored")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: photo.path)
        if access(photo.path, R_OK) != 0 {
            let denied = await pool.load(photo, size: tile)
            precondition(denied == nil, "Cache bypassed a file permission change")
        }
        try FileManager.default.removeItem(at: photo)
        let removed = await pool.load(photo, size: tile)
        precondition(removed == nil, "Cache supplied a removed file")
        let old = baseline.bytesPerRow * baseline.height
        let new = preview.bytesPerRow * preview.height
        precondition(new * 2 < old, "Unexpected thumbnail memory cost")
        print("PASS  2048×1536 JPEG, 112pt @2x, \(old) → \(new) decoded bytes. Checked resizing, replacement, removal and detail.")
    }
}
