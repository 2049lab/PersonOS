import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PhotoFixtures {
    static func trafficLight(_ url: URL) throws {
        let ctx = CGContext(data: nil, width: 880, height: 880, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0.96, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 880, height: 880))
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
        ctx.addPath(CGPath(roundedRect: CGRect(x: 270, y: 30, width: 340, height: 820),
                            cornerWidth: 55, cornerHeight: 55, transform: nil))
        ctx.fillPath()
        let lights = [CGColor(red: 0.15, green: 0.83, blue: 0.1, alpha: 1),
                      CGColor(red: 1, green: 0.78, blue: 0.1, alpha: 1),
                      CGColor(red: 1, green: 0, blue: 0.02, alpha: 1)]
        for (index, color) in lights.enumerated() {
            ctx.setFillColor(color)
            ctx.fillEllipse(in: CGRect(x: 326, y: 66 + 260 * index, width: 228, height: 228))
        }
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// A flattened screenshot, no EXIF text or caption. The line is in the upper half.
    static func write(_ url: URL, text: String?) throws {
        let context = CGContext(data: nil, width: 1320, height: 740, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(text == nil ? CGColor(red: 0.05, green: 0.25, blue: 0.99, alpha: 1)
                                         : CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1320, height: 740))
        if let text {
            let attributes = [kCTFontAttributeName as NSAttributedString.Key: CTFontCreateWithName("Helvetica-Bold" as CFString, 98, nil)]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            context.textPosition = CGPoint(x: 96, y: 514)
            CTLineDraw(line, context)
        } else {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fillEllipse(in: CGRect(x: 400, y: 120, width: 500, height: 500))
        }
        let image = context.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}
