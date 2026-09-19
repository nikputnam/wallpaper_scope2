import CoreGraphics
import Foundation
import ImageIO

/// A still image prepared as an input layer.
public struct LayerImage: Sendable {
    /// Frame-sized RGBA8, row 0 at the top.
    public let pixels: [UInt8]
    /// Size of the image as loaded, which may be larger than the frame.
    public let imageSize: SIMD2<Float>
}

public enum ImageLoader {
    public enum Error: Swift.Error {
        case cannotDecode(URL)
    }

    public static let supportedExtensions: Set<String> = ["png", "jpg", "jpeg"]

    /// Reproduces what ofApp::dragEvent() did with a dropped image: drawn unscaled
    /// at the top-left of a frame-sized FBO cleared to (255, 255, 255, 0), with OF's
    /// alpha blending on. So an image larger than the frame is cropped, a smaller
    /// one is surrounded by transparent white, and transparency is flattened
    /// towards white with alpha squared.
    public static func load(_ url: URL, frameWidth: Int, frameHeight: Int) throws -> LayerImage {
        guard
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw Error.cannotDecode(url) }
        return try layerImage(from: image, frameWidth: frameWidth, frameHeight: frameHeight, url: url)
    }

    static func layerImage(from image: CGImage, frameWidth: Int, frameHeight: Int, url: URL) throws -> LayerImage {
        var pixels = [UInt8](repeating: 0, count: frameWidth * frameHeight * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: frameWidth, height: frameHeight,
                    bitsPerComponent: 8, bytesPerRow: frameWidth * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .none
            // Core Graphics has its origin at the bottom-left; pin the image's top-left to the frame's.
            context.draw(
                image,
                in: CGRect(x: 0, y: frameHeight - image.height, width: image.width, height: image.height))
            return true
        }
        guard drawn else { throw Error.cannotDecode(url) }

        // The context holds premultiplied colour p = c * a. OF's blend onto the
        // cleared FBO gives colour c * a + (1 - a) and alpha a * a.
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Int(pixels[i + 3])
            guard a < 255 else { continue }
            for c in 0..<3 { pixels[i + c] = UInt8(min(Int(pixels[i + c]) + 255 - a, 255)) }
            pixels[i + 3] = UInt8((a * a + 127) / 255)
        }
        return LayerImage(pixels: pixels, imageSize: SIMD2(Float(image.width), Float(image.height)))
    }
}
