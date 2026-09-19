// Hexagonal.metal
// Port of hexagonal.frag: the 5 wallpaper groups on the hexagonal lattice (P3, P3M1,
// P31M, P6, P6M). Same averaging scheme as Wallpaper.metal, with 12 sectors per cell
// and, in place of the two-colour checkerboard, a three-colour rotation.
//
// The lookup tables come from SymmetryTables.hexagonal on the CPU.

#define N_SYMMETRIES 5
#define MATRICES_PER_SYMMETRY 12
#define N_SECTORS_PLUS_ONE 13
// symmetry_id of the first hexagonal group (P3).
#define ID_OFFSET 12

#define N_COLOR_DOMAINS 3
#define V1_COLOR_ROT_FACT 1
#define V2_COLOR_ROT_FACT 2

// Which sector of the unit cell (x, y) is in; 0 means "none", an error.
static inline int hexagonal_sector(constant int *sectors, float x, float y) {
    return sectors[int(x < y) + 2 * int((x + y) > 1.0) + 4 * int(y > 1.0 - 2.0 * x)
                   + 8 * int(y > 1.0 - 0.5 * x) + 16 * int(y > 0.5 - 0.5 * x)
                   + 32 * int(y > 2.0 - 2.0 * x)];
}

// color_transf[k] in the GLSL, as functions: identity, black2red, invert. Each is
// its own inverse, so color_transfI was the same table.
static inline float3 color_transf(int k, float3 c) {
    switch (k) {
        case 1: return float3(1.0 - c.r, c.b, c.g);
        case 2: return float3(1.0) - c;
        default: return c;
    }
}

// Which of the three colourings applies in lattice cell `cell`, sector `sector`.
// (The GLSL MODMOD macro is an ordinary floor-mod for every value that reaches it.)
static inline int color_domain(constant int *color_region, int group, int sector, float2 cell) {
    int sec_cf = color_region[group * N_SECTORS_PLUS_ONE + sector];
    int v1_cf = glmod(30 + int(cell.x) * V1_COLOR_ROT_FACT, N_COLOR_DOMAINS);
    int v2_cf = glmod(30 + int(cell.y) * V2_COLOR_ROT_FACT, N_COLOR_DOMAINS);
    return glmod(sec_cf + v1_cf + v2_cf, N_COLOR_DOMAINS);
}

fragment float4 hexagonal_fragment(FullscreenVertex in [[stage_in]],
                                   constant Uniforms &u [[buffer(0)]],
                                   constant float3x3 *tD [[buffer(1)]],
                                   constant float3x3 *tDinverse [[buffer(2)]],
                                   constant int *sectors [[buffer(3)]],
                                   constant int *domains [[buffer(4)]],
                                   constant int *domain [[buffer(5)]],
                                   constant int *color_region [[buffer(6)]],
                                   texture2d<float> tex0 [[texture(0)]],
                                   texture2d<float> last_frame [[texture(1)]]) {
    float2x2 unskewM = float2x2(u.unskew.xy, u.unskew.zw);
    float2x2 skewM = float2x2(u.skew.xy, u.skew.zw);
    float2 boxwh = float2(u.width, 0.0);

    // Debug colour: a group this shader has no tables for.
    int group = u.symmetry_id - ID_OFFSET;
    if (group < 0 || group >= N_SYMMETRIES) { return float4(0.0, 1.0, 0.0, 1.0); }

    float2 xy = in.position.xy;
    float2 xyS = unskewM * (xy - u.origin);
    float2 oij = floor(xyS);
    float2 fractXY = fract(xyS);

    int sector0 = hexagonal_sector(sectors, fractXY.x, fractXY.y);
    int domain0 = domain[group * N_SECTORS_PLUS_ONE + sector0];

    // Debug colour: a hole in the sector table.
    if (sector0 == 0) { return float4(1.0, 0.0, 0.0, 1.0); }

    int n_domains = domains[group];

    float2 new_xy = float2(0.0);
    float w = 0.0;

    // rgb: weighted colour sum. a: total weight of the sum (not an alpha).
    float4 averaged_vidcolor = float4(0.0);
    float new_alpha = 0.0;

    int color_domain0 = color_domain(color_region, group, sector0, oij);

    for (int i = -u.lattice_range; i <= u.lattice_range; ++i) {
        for (int j = -u.lattice_range; j <= u.lattice_range; ++j) {
            for (int domain1 = 0; domain1 < n_domains; ++domain1) {
                float3x3 M = tD[group * MATRICES_PER_SYMMETRY + domain1]
                           * tDinverse[group * MATRICES_PER_SYMMETRY + domain0];

                float2 fract_new_xyS = (M * float3(fractXY, 1.0)).xy;
                if (u.range_mode == 0) {
                    new_xy = float(i) * u.e1 + float(j) * u.e2 + u.origin + skewM * (floor(xyS) + fract_new_xyS);
                } else {
                    new_xy = float(i) * u.e1 + float(j) * u.e2 + u.origin + skewM * fract_new_xyS;
                }
                fract_new_xyS = fract(fract_new_xyS);
                int sector1 = hexagonal_sector(sectors, fract_new_xyS.x, fract_new_xyS.y);

                // The cell the sample falls in, taken before wrapping.
                float2 new_ij = floor(unskewM * (new_xy - u.origin));

                // cylindrical wrapping
                new_xy.x = glmod(new_xy.x + 5.0 * boxwh.x, boxwh.x);

                if ((new_xy.y >= 0.0) && (new_xy.y < u.height)) {
                    if (u.range_mode == 0) {
                        float ll = wrapped_distance(new_xy, xy, boxwh);
                        float mm = ll / u.weight_range;
                        w = clamp(1.0 - mm, 0.0, 1.0);
                    } else {
                        w = 1.0;
                    }

                    float4 camera_color = tex0.sample(pixelSampler, new_xy);
                    float4 feedback_color = last_frame.sample(pixelSampler, new_xy);

                    new_alpha = AMERGE(w * u.mix_f * feedback_color.a, new_alpha);
                    new_alpha = AMERGE(w * (1.0 - u.mix_f) * camera_color.a, new_alpha);

                    if (u.checkerboard == 1) {
                        // Three-colour counterchange: bring the fed-back colour from the
                        // colouring of the cell it was read from into this cell's.
                        // Only the feedback is recoloured, not the camera.
                        int color_domain1 = color_domain(color_region, group, sector1, new_ij);
                        feedback_color.rgb = color_transf(color_domain0, color_transf(color_domain1, feedback_color.rgb));
                    }
                    if ((u.intrainversion == 1) && (glmod(domain0 + domain1, 2) == 1)) {
                        camera_color.rgb = float3(1.0) - camera_color.rgb;
                        feedback_color.rgb = float3(1.0) - feedback_color.rgb;
                    }

                    averaged_vidcolor.rgb += w * (1.0 - u.mix_f) * camera_color.a * camera_color.rgb;
                    averaged_vidcolor.rgb += w * u.mix_f * feedback_color.a * feedback_color.rgb;
                    averaged_vidcolor.a += w * ((1.0 - u.mix_f) * camera_color.a + u.mix_f * feedback_color.a);
                }
            }
        }
    }

    // The GLSL divided unconditionally; with nothing accumulated that is 0/0. Its
    // result only ever had alpha 0, but a NaN must never reach the feedback texture.
    float total_weight = averaged_vidcolor.a;
    float3 rgb1 = (total_weight > 0.0) ? averaged_vidcolor.rgb / total_weight : float3(0.0);

    if (u.post_checkerboard == 1) {
        rgb1 = color_transf(color_domain0, rgb1);
    }

    float3 hsv1 = rgb2hsv(rgb1);
    hsv1 = float3(hsv1.x, hsv1.y, clamp(u.brightness_boost + hsv1.z, 0.0, 1.0));
    hsv1 = float3(hsv1.x, clamp(u.saturation_boost * hsv1.y, 0.0, 1.0), hsv1.z);

    float3 hsv2 = float3(fract(hsv1.x + u.hue_shift), hsv1.y,
                         clamp(smoothstep(u.value_m, u.value_b, hsv1.z), 0.0, 1.0));
    float3 rgb2 = hsv2rgb(hsv2);

    if ((u.post_intrainversion == 1) && (glmod(domain0, 2) == 1)) { rgb2 = float3(1.0) - rgb2; }

    return float4(rgb2, new_alpha);
}
