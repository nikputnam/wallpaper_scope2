// ImAdj.metal
// Port of imadj.frag plus the geometry of ImageInput::draw(): places one input
// layer (camera or still image) into the frame, rotated and zoomed about its
// centre, with a soft circular "spotlight" written into its alpha.

// Must match InputUniforms in Uniforms.swift.
struct InputUniforms {
    float2 offset;     // top-left of the layer's rectangle in the frame, pixels
    float2 frameSize;  // the rectangle is always one full frame in size
    float2 texScale;   // frame pixels -> source pixels
    float2 texOrigin;  // where the source starts within the texture (camera crop)
    float width;       // source size
    float height;
    float angle;
    float scale;
    float radius;
    float w;
};
static_assert(sizeof(InputUniforms) == 56, "InputUniforms layout out of sync with Uniforms.swift");

fragment float4 imadj_fragment(FullscreenVertex in [[stage_in]],
                               constant InputUniforms &u [[buffer(0)]],
                               texture2d<float> tex0 [[texture(0)]]) {
    // OF drew a frame-sized rectangle at `offset`; outside it nothing was drawn.
    float2 q = in.position.xy - u.offset;
    if (q.x < 0.0 || q.y < 0.0 || q.x >= u.frameSize.x || q.y >= u.frameSize.y) {
        discard_fragment();
    }
    float2 texCoord = q * u.texScale;
    float2 centre = 0.5 * float2(u.width, u.height);

    // As written in imadj.frag. Note this is the identity at angle = pi/2, and a
    // quarter turn at angle = 0.
    float2x2 rot = float2x2(float2(sin(u.angle), cos(u.angle)), float2(-cos(u.angle), sin(u.angle)));

    float2 xy = (u.scale * rot * (texCoord - centre)) + centre;
    float r = length(texCoord - centre);
    float4 vidColor = tex0.sample(pixelSampler, xy + u.texOrigin);

    if (!((xy.x >= 0.0) && (xy.x < u.width) && (xy.y >= 0.0) && (xy.y < u.height))) {
        vidColor.rgb = float3(1.0);
    }

    // Opaque inside radius * width, fading to clear over the next w pixels.
    float newa = max(0.0, min(1.0, (-r + (u.radius * u.width) + u.w) / u.w));
    return float4(vidColor.rgb, newa);
}
