import Metal

/// A deliberately asymmetric image (gradient, grid and a big "F") so that flips,
/// rotations and wrap seams are obvious by eye. Stands in for the camera until the
/// real inputs exist, and is the fixed input for render tests.
public enum TestPattern {
    /// RGBA8, row 0 at the top.
    public static func pixels(width: Int, height: Int) -> [UInt8] {
        var data = [UInt8](repeating: 255, count: width * height * 4)

        // The "F", in units of height/12, anchored near the top-left corner.
        let unit = height / 12
        let bars: [(x: Int, y: Int, w: Int, h: Int)] = [
            (2, 2, 1, 7),  // stem
            (3, 2, 4, 1),  // top arm
            (3, 5, 3, 1),  // middle arm
        ]

        for y in 0..<height {
            for x in 0..<width {
                var r = Float(x) / Float(width - 1)
                var g = Float(y) / Float(height - 1)
                var b: Float = 0.5

                if x % 80 == 0 || y % 80 == 0 {
                    (r, g, b) = (0.15, 0.15, 0.15)
                }
                for bar in bars
                where x >= bar.x * unit && x < (bar.x + bar.w) * unit
                    && y >= bar.y * unit && y < (bar.y + bar.h) * unit {
                    (r, g, b) = (1, 1, 1)
                }

                let i = (y * width + x) * 4
                data[i] = UInt8(r * 255)
                data[i + 1] = UInt8(g * 255)
                data[i + 2] = UInt8(b * 255)
            }
        }
        return data
    }

    public static func makeTexture(device: MTLDevice, width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }

        pixels(width: width, height: height).withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                withBytes: bytes.baseAddress!, bytesPerRow: width * 4)
        }
        return texture
    }
}
