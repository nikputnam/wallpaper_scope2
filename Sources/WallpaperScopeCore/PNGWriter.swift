import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum PNGWriter {
    public enum Error: Swift.Error {
        case cannotCreateImage
        case cannotWrite(URL)
    }

    /// Writes straight-alpha RGBA8 pixels (row 0 at the top) as a PNG. With `opaque`
    /// the alpha bytes are ignored and the file is plain RGB.
    public static func write(rgba: [UInt8], width: Int, height: Int, opaque: Bool = false, to url: URL) throws {
        precondition(rgba.count == width * height * 4)

        guard
            let provider = CGDataProvider(data: Data(rgba) as CFData),
            let image = CGImage(
                width: width, height: height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(
                    rawValue: (opaque ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.last).rawValue),
                provider: provider, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent)
        else { throw Error.cannotCreateImage }

        guard
            let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw Error.cannotWrite(url) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Error.cannotWrite(url) }
    }
}
