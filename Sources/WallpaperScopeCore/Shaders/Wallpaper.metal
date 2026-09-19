// Wallpaper.metal
// Port of wallpaper.frag: the 12 wallpaper groups on rhombic, oblique, rectangular
// and square lattices. For every output pixel, averages the input (and last frame's
// output) over the pixel's images under the symmetry group and nearby lattice
// translations.
//
// The lookup tables come from SymmetryTables.wallpaper on the CPU.

#define N_SYMMETRIES 12
#define MATRICES_PER_SYMMETRY 8
#define N_SECTORS_PLUS_ONE 17

#define AMERGE(S, D) ((S) + (D) * (1.0 - (S)))

// Which triangular sector of the unit cell (x, y) is in; 0 means "none", an error.
static inline int wallpaper_sector(constant int *sectors, float x, float y) {
    return sectors[int(x < y) + 2 * int((x + y) < 1.0) + 4 * int(x < 0.5) + 8 * int(y < 0.5)
                   + 16 * int((y < 0.5 - x) || (y > 1.5 - x) || (y < x - 0.5) || (y > x + 0.5))];
}

// Distance on the cylinder: the frame wraps around in x.
static inline float wrapped_distance(float2 a, float2 b, float2 boxwh) {
    return min(length(b + boxwh - a), min(length(a - b), length(a + boxwh - b)));
}

fragment float4 wallpaper_fragment(FullscreenVertex in [[stage_in]],
                                   constant Uniforms &u [[buffer(0)]],
                                   constant float3x3 *tD [[buffer(1)]],
                                   constant float3x3 *tDinverse [[buffer(2)]],
                                   constant int *sectors [[buffer(3)]],
                                   constant int *domains [[buffer(4)]],
                                   constant int *domain [[buffer(5)]],
                                   texture2d<float> tex0 [[texture(0)]],
                                   texture2d<float> last_frame [[texture(1)]]) {
    float2x2 unskewM = float2x2(u.unskew.xy, u.unskew.zw);
    float2x2 skewM = float2x2(u.skew.xy, u.skew.zw);
    float2 boxwh = float2(u.width, 0.0);

    float2 xy = in.position.xy;
    float2 xyS = unskewM * (xy - u.origin);
    float2 fractXY = fract(xyS);

    // Debug colours: a group this shader has no tables for, or a hole in the sector table.
    if (u.symmetry_id < 0 || u.symmetry_id >= N_SYMMETRIES) { return float4(0.0, 1.0, 0.0, 1.0); }

    int sector0 = wallpaper_sector(sectors, fractXY.x, fractXY.y);
    int domain0 = domain[u.symmetry_id * N_SECTORS_PLUS_ONE + sector0];

    if (sector0 == 0) { return float4(1.0, 1.0, 0.0, 1.0); }
    if (sector0 > N_SECTORS_PLUS_ONE - 1) { return float4(0.0, 1.0, 1.0, 1.0); }

    int n_domains = domains[u.symmetry_id];

    float2 new_xy = float2(0.0);
    float w = 0.0;

    // rgb: weighted colour sum. a: total weight of the sum (not an alpha).
    float4 averaged_vidcolor = float4(0.0);
    float new_alpha = 0.0;

    const float epsilon = 0.01;

    for (int i = -u.lattice_range; i <= u.lattice_range; ++i) {
        for (int j = -u.lattice_range; j <= u.lattice_range; ++j) {
            for (int domain1 = 0; domain1 < n_domains; ++domain1) {
                float3x3 M = tD[u.symmetry_id * MATRICES_PER_SYMMETRY + domain1]
                           * tDinverse[u.symmetry_id * MATRICES_PER_SYMMETRY + domain0];
                float2 imageS = (M * float3(fractXY, 1.0)).xy;

                if (u.range_mode == 0) {
                    new_xy = float(i) * u.e1 + float(j) * u.e2 + u.origin + skewM * (floor(xyS) + imageS);
                } else {
                    new_xy = float(i) * u.e1 + float(j) * u.e2 + u.origin + skewM * imageS;
                }

                // cylindrical wrapping
                new_xy.x = glmod(new_xy.x + float(u.lattice_range) * boxwh.x, boxwh.x);

                if ((new_xy.y >= 0.0) && (new_xy.y < u.height)) {
                    if (u.range_mode == 0) {
                        float ll = wrapped_distance(new_xy, xy, boxwh);
                        float mm = ll / u.weight_range;
                        w = clamp(1.0 - mm, 0.0, 1.0);
                    } else {
                        w = 1.0;
                    }

                    if (w > epsilon) {
                        float4 camera_color = tex0.sample(pixelSampler, new_xy);
                        float4 feedback_color = last_frame.sample(pixelSampler, new_xy);

                        new_alpha = AMERGE(w * u.mix_f * feedback_color.a, new_alpha);
                        new_alpha = AMERGE(w * (1.0 - u.mix_f) * camera_color.a, new_alpha);

                        if ((u.checkerboard == 1) && (glmod(i + j, 2) == 1)) {
                            camera_color.rgb = float3(1.0) - camera_color.rgb;
                            feedback_color.rgb = float3(1.0) - feedback_color.rgb;
                        }

                        if ((u.intrainversion == 1) && (glmod(domain0 + domain1, 2) == 1)) {
                            camera_color.rgb = float3(1.0) - camera_color.rgb;
                            feedback_color.rgb = float3(1.0) - feedback_color.rgb;
                        }

                        float weight_incr = 0.0;
                        averaged_vidcolor.rgb += w * (1.0 - u.mix_f) * camera_color.a * camera_color.rgb;
                        weight_incr += w * (1.0 - u.mix_f) * camera_color.a;
                        averaged_vidcolor.rgb += w * u.mix_f * feedback_color.a * feedback_color.rgb;
                        weight_incr += w * u.mix_f * feedback_color.a;

                        averaged_vidcolor.a += weight_incr;
                    }
                }
            }
        }
    }

    // The GLSL divided unconditionally; with nothing accumulated that is 0/0. Its
    // result only ever had alpha 0, but a NaN must never reach the feedback texture.
    float total_weight = averaged_vidcolor.a;
    float3 rgb1 = (total_weight > 0.0) ? averaged_vidcolor.rgb / total_weight : float3(0.0);

    float3 hsv1 = rgb2hsv(rgb1);
    hsv1 = float3(hsv1.x, hsv1.y, clamp(u.brightness_boost + hsv1.z, 0.0, 1.0));
    hsv1 = float3(hsv1.x, clamp(u.saturation_boost * hsv1.y, 0.0, 1.0), hsv1.z);

    float3 hsv2 = float3(fract(hsv1.x + u.hue_shift), hsv1.y,
                         clamp(smoothstep(u.value_m, u.value_b, hsv1.z), 0.0, 1.0));
    float3 rgb2 = hsv2rgb(hsv2);

    float2 ij = floor(xyS);
    if ((u.post_checkerboard == 1) && (glmod(ij.x + ij.y, 2.0) == 1.0)) { rgb2 = float3(1.0) - rgb2; }
    if ((u.post_intrainversion == 1) && (glmod(domain0, 2) == 1)) { rgb2 = float3(1.0) - rgb2; }

    return float4(rgb2, new_alpha);
}
