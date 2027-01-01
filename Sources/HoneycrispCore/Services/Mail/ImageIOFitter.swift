import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Fits images with ImageIO. A small image in a format MCP clients read
/// passes through untouched. Anything else becomes a JPEG on white, drawn
/// smaller until it fits. It reads only the bytes it is handed. Anyone can
/// send an email, and macOS has decoders for many rare formats, so a format
/// outside the short list here is refused before its image is decoded.
public struct ImageIOFitter: MailImageFitting {
    /// Bigger than this on a side and the model scales it down anyway.
    private static let longestSide = 1_568
    private static let readable = [
        "public.png": "image/png", "public.jpeg": "image/jpeg",
        "com.compuserve.gif": "image/gif", "org.webmproject.webp": "image/webp",
    ]
    /// iPhone photos. Clients may not read these, so they become JPEGs.
    private static let convertible: Set<String> = ["public.heic", "public.heif"]

    public init() {}

    public func fit(_ image: Data, maxBytes: Int) -> FittedImage? {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
            let type = CGImageSourceGetType(source) as String?,
            Self.readable[type] != nil || Self.convertible.contains(type),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let longest = max(width, height)
        if image.count <= maxBytes, longest <= Self.longestSide,
            let mimeType = Self.readable[type]
        {
            return FittedImage(data: image, mimeType: mimeType)
        }
        let start = min(longest, Self.longestSide)
        for side in [start] + [1_024, 768, 512, 320].filter({ $0 < start }) {
            guard let drawn = Self.draw(source, longestSide: side) else { return nil }
            for quality in [0.8, 0.5] {
                if let data = Self.jpeg(drawn, quality: quality), data.count <= maxBytes {
                    return FittedImage(data: data, mimeType: "image/jpeg")
                }
            }
        }
        return nil
    }

    /// JPEG has no transparency, so a clear background becomes white.
    private static func draw(_ source: CGImageSource, longestSide: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ]
        guard
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        return context.makeImage()
    }

    private static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
