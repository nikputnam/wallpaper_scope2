import simd

/// Mirrors `struct Uniforms` in Shaders/Common.metal field for field.
/// The layout is pinned by UniformsLayoutTests and by a static_assert on the MSL side.
public struct Uniforms {
    /// 2x2 matrices packed column-major as (m00, m01, m10, m11), as in the GLSL version.
    public var unskew = SIMD4<Float>(1, 0, 0, 1)
    public var skew = SIMD4<Float>(1, 0, 0, 1)

    public var mouse = SIMD2<Float>(0, 0)
    public var origin = SIMD2<Float>(0, 0)
    public var e1 = SIMD2<Float>(1, 0)
    public var e2 = SIMD2<Float>(0, 1)

    public var width: Float = 0
    public var height: Float = 0
    public var time: Float = 0
    public var offset: Float = 0
    public var mixF: Float = 0
    public var hueShift: Float = 0
    public var saturationBoost: Float = 1
    public var brightnessBoost: Float = 0
    public var valueB: Float = 1
    public var valueM: Float = 0
    public var weightRange: Float = 500

    public var checkerboard: Int32 = 0
    public var intrainversion: Int32 = 0
    public var postCheckerboard: Int32 = 0
    public var postIntrainversion: Int32 = 0
    public var latticeRange: Int32 = 0
    public var symmetryID: Int32 = 0
    public var rangeMode: Int32 = 0

    public init() {}

    /// Port of ofApp::setUniforms().
    @MainActor
    public init(
        parameters: Parameters, lattice: Lattice, group: SymmetryGroup,
        elapsed: Float, width: Int, height: Int
    ) {
        let unskewM = lattice.unskew
        let skewM = lattice.skew
        unskew = SIMD4(lowHalf: unskewM.columns.0, highHalf: unskewM.columns.1)
        skew = SIMD4(lowHalf: skewM.columns.0, highHalf: skewM.columns.1)

        origin = lattice.origin
        e1 = lattice.e1
        e2 = lattice.e2

        self.width = Float(width)
        self.height = Float(height)
        time = elapsed * 0.1
        offset = time * 20

        // The sliders are logarithmic.
        mixF = 1 - exp(parameters.logMix)
        hueShift = parameters.hueShift
        saturationBoost = exp(parameters.logSaturationBoost)
        let b = parameters.logBrightnessBoost
        brightnessBoost = b >= 0 ? exp(b) - 1 : 1 - exp(-b)
        valueB = parameters.valueB
        valueM = parameters.valueM
        weightRange = parameters.weightRange

        checkerboard = parameters.checkerboard ? 1 : 0
        intrainversion = parameters.intrainversion ? 1 : 0
        // The post_* effects are applied by a separate pass, not the main one.
        postCheckerboard = 0
        postIntrainversion = 0
        latticeRange = Int32(parameters.latticeRange)
        symmetryID = Int32(group.rawValue)
        rangeMode = parameters.infiniteRange ? 1 : 0
    }
}

/// Mirrors `struct DisplayUniforms` in Shaders/Passes.metal.
public struct DisplayUniforms {
    public var drawableSize: SIMD2<Float>
    public var imageSize: SIMD2<Float>
    public var padding: Float
    public var copies: Int32

    public init(drawableSize: SIMD2<Float>, imageSize: SIMD2<Float>, padding: Float, copies: Int32) {
        self.drawableSize = drawableSize
        self.imageSize = imageSize
        self.padding = padding
        self.copies = copies
    }
}
