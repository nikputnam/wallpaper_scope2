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
