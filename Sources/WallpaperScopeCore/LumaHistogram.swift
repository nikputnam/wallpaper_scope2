/// CPU reference for the auto-brightness kernels in Shaders/LumaScale.metal; a port
/// of ofApp::imageHistogram(). The renderer does this on the GPU; this version
/// exists to say what the right answer is.
public enum LumaHistogram {
    public static let binCount = 256
    /// Only every 31st pixel (in row-major order) is looked at.
    public static let sampleStride = 31

    public static func sampleCount(width: Int, height: Int) -> Int {
        (width * height + sampleStride - 1) / sampleStride
    }

    /// `binCount + 1` bins of Rec. 709 luma, from RGBA8 pixels.
    public static func counts(rgba: [UInt8]) -> [UInt32] {
        var counts = [UInt32](repeating: 0, count: binCount + 1)
        for i in stride(from: 0, to: rgba.count, by: 4 * sampleStride) {
            let (r, g, b) = (Float(rgba[i]), Float(rgba[i + 1]), Float(rgba[i + 2]))
            let lum = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 256
            counts[min(max(Int(lum * Float(binCount)), 0), binCount)] += 1
        }
        return counts
    }

    /// The luma levels (0...1) cutting off the darkest and the brightest 10% of samples.
    public static func thresholds(counts: [UInt32], sampleCount: Int) -> (low: Float, high: Float) {
        let bc = Int(0.1 * Float(sampleCount))

        var t0 = 0
        var total = 0
        while total < bc && t0 < binCount {
            total += Int(counts[t0])
            t0 += 1
        }

        var t1 = binCount
        total = 0
        while total < bc && t1 >= 0 {
            total += Int(counts[t1])
            t1 -= 1
        }
        return (Float(t0) / Float(binCount), Float(t1) / Float(binCount))
    }
}
