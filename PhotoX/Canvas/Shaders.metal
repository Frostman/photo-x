#include <metal_stdlib>
using namespace metal;

struct Vertex {
    float2 position;
    float2 texCoord;
};

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
};

struct FragmentUniforms {
    int showClipping;       // 0 / 1
    int showPeaking;        // 0 / 1
    float peakingThreshold; // 0..1 (typ. 0.15)
    int linearize;          // 1: texture holds sRGB-curve values (packed 10-bit)
    int sourceP3;           // 1: texture is Display P3; 0: sRGB
};

vertex VertexOut vertex_main(uint vertexID [[vertex_id]],
                              constant Vertex *vertices [[buffer(0)]]) {
    VertexOut out;
    out.position = float4(vertices[vertexID].position, 0.0, 1.0);
    out.texCoord = vertices[vertexID].texCoord;
    return out;
}

static inline float luma(float3 rgb) {
    return dot(rgb, float3(0.299, 0.587, 0.114));
}

/// sRGB transfer function, encoded → linear. `_srgb` texture formats do
/// this in the sampler; packed 10-bit has no `_srgb` format, so it's done
/// here. Clipping and peaking below work on linear values either way.
static inline float3 srgbToLinear(float3 c) {
    return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}

/// Linear sRGB → linear Display P3 (both D65). Rows of the matrix.
static inline float3 srgbToP3(float3 c) {
    return float3(dot(float3(0.8224621, 0.1775380, 0.0000000), c),
                  dot(float3(0.0331941, 0.9668058, 0.0000000), c),
                  dot(float3(0.0170827, 0.0723974, 0.9105199), c));
}

/// sRGB transfer function, linear → encoded (Display P3 uses the same curve).
static inline float3 linearToSRGB(float3 c) {
    c = clamp(c, 0.0, 1.0);
    return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
}

/// The image as displayed: mip-filtered, so a zoomed-out view averages the
/// pixels under each screen pixel instead of picking one. Linear, in the
/// texture's own primaries.
static inline float3 texel(texture2d<float> tex, sampler smp, float2 uv, int linearize) {
    float3 c = tex.sample(smp, uv).rgb;
    return linearize != 0 ? srgbToLinear(c) : c;
}

/// Full-resolution pixels (mip level 0), for the clipping and peaking
/// overlays: they judge the photo's own pixels at any zoom.
static inline float3 texel0(texture2d<float> tex, sampler smp, float2 uv, int linearize) {
    float3 c = tex.sample(smp, uv, level(0)).rgb;
    return linearize != 0 ? srgbToLinear(c) : c;
}

/// The layer (`CanvasRenderer.layerPixelFormat`) is 10-bit Display P3 with
/// no `_srgb` variant: everything is composed in linear P3, then encoded.
/// Overlay colours are given in linear sRGB, as they were on the old sRGB
/// layer, so they look the same.
fragment float4 fragment_main(VertexOut in [[stage_in]],
                               texture2d<float> baseTex [[texture(0)]],
                               constant FragmentUniforms& u [[buffer(0)]]) {
    constexpr sampler smp(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float3 c = texel(baseTex, smp, in.texCoord, u.linearize);
    float3 shown = u.sourceP3 != 0 ? c : srgbToP3(c);

    // Clipping and peaking work on the source's linear values, so their
    // thresholds mean the same for sRGB and P3 images.
    if (u.showClipping != 0) {
        float3 full = texel0(baseTex, smp, in.texCoord, u.linearize);
        float maxc = max(max(full.r, full.g), full.b);
        if (maxc >= 0.99) {
            return float4(linearToSRGB(srgbToP3(float3(1.0, 0.0, 1.0))), 1.0);
        }
        if (maxc <= 0.02) {
            return float4(linearToSRGB(srgbToP3(float3(0.0, 0.4, 1.0))), 1.0);
        }
    }

    if (u.showPeaking != 0) {
        // Sobel on luminance, sampling 8 neighbors at the source texel spacing.
        float2 ts = 1.0 / float2(baseTex.get_width(), baseTex.get_height());
        float tl = luma(texel0(baseTex, smp, in.texCoord + ts * float2(-1, -1), u.linearize));
        float t  = luma(texel0(baseTex, smp, in.texCoord + ts * float2( 0, -1), u.linearize));
        float tr = luma(texel0(baseTex, smp, in.texCoord + ts * float2( 1, -1), u.linearize));
        float l  = luma(texel0(baseTex, smp, in.texCoord + ts * float2(-1,  0), u.linearize));
        float r  = luma(texel0(baseTex, smp, in.texCoord + ts * float2( 1,  0), u.linearize));
        float bl = luma(texel0(baseTex, smp, in.texCoord + ts * float2(-1,  1), u.linearize));
        float b  = luma(texel0(baseTex, smp, in.texCoord + ts * float2( 0,  1), u.linearize));
        float br = luma(texel0(baseTex, smp, in.texCoord + ts * float2( 1,  1), u.linearize));
        float gx = -tl - 2.0 * l - bl + tr + 2.0 * r + br;
        float gy = -tl - 2.0 * t - tr + bl + 2.0 * b + br;
        float edge = sqrt(gx * gx + gy * gy);
        if (edge > u.peakingThreshold) {
            float strength = clamp((edge - u.peakingThreshold) * 4.0, 0.0, 0.9);
            float3 peakCol = srgbToP3(float3(1.0, 0.13, 0.0));
            return float4(linearToSRGB(mix(shown, peakCol, strength)), 1.0);
        }
    }

    return float4(linearToSRGB(shown), 1.0);
}
