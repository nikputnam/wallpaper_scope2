// Passes.metal
// Utility passes: texture copy and the on-screen presentation.

// 1:1 copy between equally sized textures.
fragment float4 copy_fragment(FullscreenVertex in [[stage_in]],
                              texture2d<float> src [[texture(0)]]) {
    return src.sample(pixelSampler, in.position.xy);
}

// Must match DisplayUniforms in Uniforms.swift.
struct DisplayUniforms {
    float2 drawableSize;
    float2 imageSize;
    float padding;
    int copies;
};
static_assert(sizeof(DisplayUniforms) == 24, "DisplayUniforms layout out of sync with Uniforms.swift");

// Draws `copies` side-by-side copies of the pattern on a white background, the way
// ofApp::draw() did, so the cylindrical wrap seam is visible. The canvas is
// aspect-fitted and centred in the drawable.
fragment float4 display_fragment(FullscreenVertex in [[stage_in]],
                                 constant DisplayUniforms &u [[buffer(0)]],
                                 texture2d<float> src [[texture(0)]]) {
    const float4 background = float4(1.0);

    float2 canvas = float2(float(u.copies) * u.imageSize.x, u.imageSize.y) + 2.0 * u.padding;
    float fit = min(u.drawableSize.x / canvas.x, u.drawableSize.y / canvas.y);
    float2 p = (in.position.xy - 0.5 * (u.drawableSize - fit * canvas)) / fit - u.padding;

    if (p.x < 0.0 || p.y < 0.0 || p.x >= float(u.copies) * u.imageSize.x || p.y >= u.imageSize.y) {
        return background;
    }
    p.x = glmod(p.x, u.imageSize.x);

    float4 c = src.sample(pixelSampler, p);
    return float4(mix(background.rgb, c.rgb, c.a), 1.0);
}
