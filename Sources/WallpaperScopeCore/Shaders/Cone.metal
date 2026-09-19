// Cone.metal
// The 3D vessel drawn over the display, textured with the pattern. Reproduces
// OpenGL's fixed-function per-vertex lighting as the OF app used it: three diffuse
// point lights plus the default 0.2 ambient, modulating the texture.

// Must match ConeVertex in Cone.swift.
struct ConeVertexIn {
    float4 position;
    float2 texCoord;
};

// Must match ConeUniforms in Cone.swift.
struct ConeUniforms {
    float4x4 modelView;
    float4x4 projection;
    float4 normal;  // eye space; one for the whole mesh
    float4 lightPosition[3];  // eye space
    float4 lightDiffuse[3];
};
static_assert(sizeof(ConeUniforms) == 240, "ConeUniforms layout out of sync with Cone.swift");

struct ConeVaryings {
    float4 position [[position]];
    float2 texCoord;
    float3 lit;
};

vertex ConeVaryings cone_vertex(uint vid [[vertex_id]],
                                constant ConeVertexIn *vertices [[buffer(0)]],
                                constant ConeUniforms &u [[buffer(1)]]) {
    float4 eye = u.modelView * float4(vertices[vid].position.xyz, 1.0);

    float3 lit = float3(0.2);
    for (int i = 0; i < 3; ++i) {
        float3 toLight = normalize(u.lightPosition[i].xyz - eye.xyz);
        lit += u.lightDiffuse[i].rgb * max(dot(u.normal.xyz, toLight), 0.0);
    }

    ConeVaryings out;
    out.position = u.projection * eye;
    out.texCoord = vertices[vid].texCoord;
    out.lit = clamp(lit, 0.0, 1.0);
    return out;
}

fragment float4 cone_fragment(ConeVaryings in [[stage_in]],
                              texture2d<float> pattern [[texture(0)]]) {
    float4 c = pattern.sample(pixelSampler, in.texCoord);
    return float4(c.rgb * in.lit, c.a);
}
