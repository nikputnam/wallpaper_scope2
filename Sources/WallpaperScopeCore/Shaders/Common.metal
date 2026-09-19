// Common.metal
// Prepended to every other shader file by ShaderLibrary (runtime-compiled Metal
// source cannot #include sibling files), so nothing here may be defined twice.

#include <metal_stdlib>
using namespace metal;

// Must match Uniforms in Uniforms.swift field for field. Widest-aligned members
// come first so the layout is identical in Swift and MSL.
struct Uniforms {
    float4 unskew;   // mat2, column-major: (m00, m01, m10, m11)
    float4 skew;

    float2 mouse;
    float2 origin;
    float2 e1;
    float2 e2;

    float width;
    float height;
    float time;
    float offset;
    float mix_f;
    float hue_shift;
    float saturation_boost;
    float brightness_boost;
    float value_b;
    float value_m;
    float weight_range;

    int checkerboard;
    int intrainversion;
    int post_checkerboard;
    int post_intrainversion;
    int lattice_range;
    int symmetry_id;
    int range_mode;
};
static_assert(sizeof(Uniforms) == 144, "Uniforms layout out of sync with Uniforms.swift");

// The openFrameworks app used sampler2DRect everywhere, so all texture
// coordinates in this project are in pixels, origin top-left.
constexpr sampler pixelSampler(coord::pixel, filter::linear, address::clamp_to_edge);

// GLSL mod(): floor-based, result has the sign of y. MSL fmod() and % truncate.
static inline float glmod(float x, float y) { return x - y * floor(x / y); }
static inline float2 glmod(float2 x, float y) { return x - y * floor(x / y); }
static inline int glmod(int x, int y) { int r = x % y; return (r < 0) ? r + y : r; }

struct FullscreenVertex {
    float4 position [[position]];
};

// One oversized triangle covering the viewport. Fragment functions take their
// pixel coordinate from [[position]], which matches the rect-texture convention.
vertex FullscreenVertex fullscreen_vertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    FullscreenVertex out;
    out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return out;
}
