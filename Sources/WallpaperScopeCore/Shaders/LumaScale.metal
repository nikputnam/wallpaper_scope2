// LumaScale.metal
// Auto-brightness for the feedback loop: port of luma_scale.frag, plus GPU versions
// of ofApp::imageHistogram(), which read the frame back to the CPU every frame.
// Here the histogram, the thresholds and their use all stay on the GPU within one
// frame, so there is no stall and no added latency.

// Must match LumaHistogram in LumaHistogram.swift.
#define NBINS 256
#define SAMPLE_STRIDE 31

// thresholds[0], thresholds[1]: the t1, t2 uniforms of luma_scale.frag.
fragment float4 luma_scale_fragment(FullscreenVertex in [[stage_in]],
                                    constant float *thresholds [[buffer(0)]],
                                    texture2d<float> tex0 [[texture(0)]]) {
    float4 vidColor = tex0.sample(pixelSampler, in.position.xy);
    float3 rgb2 = smoothstep(float3(thresholds[0]), float3(thresholds[1]), vidColor.rgb);
    return float4(rgb2, vidColor.a);
}

// Luma histogram over every SAMPLE_STRIDE-th pixel in row-major order.
// `bins` has NBINS + 1 entries and must be zeroed beforehand.
kernel void luma_histogram(texture2d<float, access::read> src [[texture(0)]],
                           device atomic_uint *bins [[buffer(0)]],
                           uint n [[thread_position_in_grid]]) {
    uint width = src.get_width();
    uint k = n * SAMPLE_STRIDE;
    if (k >= width * src.get_height()) { return; }

    float3 c = round(src.read(uint2(k % width, k / width)).rgb * 255.0);
    float lum = (0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b) / 256.0;
    int bin = clamp(int(lum * float(NBINS)), 0, NBINS);
    atomic_fetch_add_explicit(&bins[bin], 1, memory_order_relaxed);
}

// The luma levels below and above which 10% of the samples lie.
kernel void luma_thresholds(device uint *bins [[buffer(0)]],
                            device float *thresholds [[buffer(1)]],
                            constant uint &sample_count [[buffer(2)]]) {
    int bc = int(0.1 * float(sample_count));

    int t0 = 0;
    int total = 0;
    while ((total < bc) && (t0 < NBINS)) {
        total += int(bins[t0]);
        t0 += 1;
    }

    int t1 = NBINS;
    total = 0;
    while ((total < bc) && (t1 >= 0)) {
        total += int(bins[t1]);
        t1 -= 1;
    }

    thresholds[0] = float(t0) / float(NBINS);
    thresholds[1] = float(t1) / float(NBINS);
}
