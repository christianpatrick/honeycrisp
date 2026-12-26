import CoreGraphics
import Foundation
import ImageIO
import Testing
import HoneycrispCore

/// A PNG of random gray blocks, which compresses badly enough to test
/// limits, or a fully clear one.
private func makePNG(width: Int, height: Int, clear: Bool = false) throws -> Data {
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
    let data = NSMutableData()
    let destination = try #require(
        CGImageDestinationCreateWithData(
            data as CFMutableData, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

private func decode(_ data: Data) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
}

/// GH-24: embedded images that fit in a tool result.
@Suite("ImageIO fitter")
struct ImageIOFitterTests {
    @Test("a small image passes through untouched")
    func passThrough() throws {
        let png = try makePNG(width: 64, height: 64)
        #expect(
            ImageIOFitter().fit(png, maxBytes: 1_000_000)
                == FittedImage(data: png, mimeType: "image/png"))
    }

    @Test("a big image shrinks under the limit and keeps its shape")
    func shrinks() throws {
        let png = try makePNG(width: 3_000, height: 1_500)
        let fitted = try #require(ImageIOFitter().fit(png, maxBytes: 60_000))
        #expect(fitted.mimeType == "image/jpeg")
        #expect(fitted.data.count <= 60_000)
        let image = try decode(fitted.data)
        #expect(image.width <= 1_568)
        #expect(abs(Double(image.width) / Double(image.height) - 2) < 0.05)
    }

    @Test("a clear background becomes white, not black")
    func transparency() throws {
        let png = try makePNG(width: 2_000, height: 2_000, clear: true)
        let fitted = try #require(ImageIOFitter().fit(png, maxBytes: 1_000_000))
        let image = try decode(fitted.data)
        let bytes = try #require(image.dataProvider?.data as Data?)
        #expect(bytes.first ?? 0 > 250)
    }

    @Test("bytes that are not an image, and an impossible limit, give nil")
    func refuses() throws {
        #expect(ImageIOFitter().fit(Data("not an image".utf8), maxBytes: 1_000) == nil)
        let png = try makePNG(width: 800, height: 800)
        #expect(ImageIOFitter().fit(png, maxBytes: 10) == nil)
    }
}
