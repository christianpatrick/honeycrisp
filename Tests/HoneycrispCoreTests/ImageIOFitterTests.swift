import CoreGraphics
import Foundation
import ImageIO
import Testing
import HoneycrispCore

/// An image of random gray blocks, which compresses badly enough to test
/// limits, or a fully clear one. A PNG unless told otherwise.
private func makeImage(
    width: Int, height: Int, clear: Bool = false, type: String = "public.png"
) throws -> Data {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    if !clear {
        var generator = SystemRandomNumberGenerator()
        for x in stride(from: 0, to: width, by: 8) {
            for y in stride(from: 0, to: height, by: 8) {
                let gray = CGFloat.random(in: 0...1, using: &generator)
                context.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
                context.fill(CGRect(x: x, y: y, width: 8, height: 8))
            }
        }
    }
    let image = try #require(context.makeImage())
    return try #require(encode(image, as: type))
}

/// nil when this machine cannot write the format.
private func encode(_ image: CGImage, as type: String) -> Data? {
    let data = NSMutableData()
    guard
        let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, type as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
}

private func decode(_ data: Data) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
}

/// Some virtual machines have no HEIC encoder, so the HEIC test asks first.
/// It runs outside any test, so it must not use #expect or #require.
private let canWriteHEIC: Bool = {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
        let context = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
        let image = context.makeImage()
    else { return false }
    return encode(image, as: "public.heic") != nil
}()

/// GH-24: embedded images that fit in a tool result.
@Suite("ImageIO fitter")
struct ImageIOFitterTests {
    @Test("a small image passes through untouched")
    func passThrough() throws {
        let png = try makeImage(width: 64, height: 64)
        #expect(
            ImageIOFitter().fit(png, maxBytes: 1_000_000)
                == FittedImage(data: png, mimeType: "image/png"))
    }

    @Test("a big image shrinks under the limit and keeps its shape")
    func shrinks() throws {
        let png = try makeImage(width: 3_000, height: 1_500)
        let fitted = try #require(ImageIOFitter().fit(png, maxBytes: 60_000))
        #expect(fitted.mimeType == "image/jpeg")
        #expect(fitted.data.count <= 60_000)
        let image = try decode(fitted.data)
        #expect(image.width <= 1_568)
        #expect(abs(Double(image.width) / Double(image.height) - 2) < 0.05)
    }

    @Test("a clear background becomes white, not black")
    func transparency() throws {
        let png = try makeImage(width: 2_000, height: 2_000, clear: true)
        let fitted = try #require(ImageIOFitter().fit(png, maxBytes: 1_000_000))
        let image = try decode(fitted.data)
        let bytes = try #require(image.dataProvider?.data as Data?)
        #expect(bytes.first ?? 0 > 250)
    }

    @Test("bytes that are not an image, and an impossible limit, give nil")
    func refuses() throws {
        #expect(ImageIOFitter().fit(Data("not an image".utf8), maxBytes: 1_000) == nil)
        let png = try makeImage(width: 800, height: 800)
        #expect(ImageIOFitter().fit(png, maxBytes: 10) == nil)
    }

    @Test(
        "a format outside the short list is never decoded, even when it is a real image",
        arguments: ["public.tiff", "com.microsoft.bmp", "com.adobe.pdf"])
    func refusesOtherFormats(type: String) throws {
        let image = try makeImage(width: 64, height: 64, type: type)
        #expect(ImageIOFitter().fit(image, maxBytes: 1_000_000) == nil)
    }

    @Test("a GIF passes through untouched")
    func gif() throws {
        let gif = try makeImage(width: 64, height: 64, type: "com.compuserve.gif")
        #expect(
            ImageIOFitter().fit(gif, maxBytes: 1_000_000)
                == FittedImage(data: gif, mimeType: "image/gif"))
    }

    @Test("an iPhone photo in HEIC becomes a JPEG", .enabled(if: canWriteHEIC))
    func heic() throws {
        let heic = try makeImage(width: 64, height: 64, type: "public.heic")
        #expect(ImageIOFitter().fit(heic, maxBytes: 1_000_000)?.mimeType == "image/jpeg")
    }
}
