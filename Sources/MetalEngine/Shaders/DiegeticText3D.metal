// Arboris AI OS — Clean-Room MSL Shader (Apache 2.0 / MIT)
// DiegeticText3D.metal: Renderização 3D diegética 100% Metal de texto e medidas (grade 5×7 procedural)
// sobre painéis curvos CB-01..CB-06 e âncoras do SecondBrainStore (0% HUD 2D, 0 fontes externas).

#include <metal_stdlib>
using namespace metal;

constant uint GSDX_GLYPH_VERIFIED_BIT  = 1u << 16;
constant uint GSDX_GLYPH_BILLBOARD_BIT = 1u << 17;

// Struct GPU alinhada em 16 B (exatos 32 bytes) — espelha DiegeticGlyphInstanceGPU em Swift.
struct DiegeticGlyphInstanceGPU {
    float4 worldPosAndSize; // xyz = posição 3D, w = altura do glifo em metros
    uint4  glyphMeta;       // x = maskLow32, y = maskHigh3 | (idx<<8) | flags, z = rgba8, w = azimuthBits
};

static_assert(sizeof(DiegeticGlyphInstanceGPU) == 32, "DiegeticGlyphInstanceGPU deve ter 32 bytes exatos");

struct DiegeticTextUniforms {
    float4x4 viewProj;
    float2   viewportSize;
    float    timeSeconds;
    uint     glyphCount;
};

struct DiegeticGlyphVertexOut {
    float4 position     [[position]];
    float2 uv;
    float4 color;
    uint   maskLow      [[flat]];
    uint   maskHigh     [[flat]];
    uint   verifiedFlag [[flat]];
};

inline float4 unpackRGBA8(uint packed) {
    return float4(
        float( packed        & 0xFFu),
        float((packed >>  8) & 0xFFu),
        float((packed >> 16) & 0xFFu),
        float((packed >> 24) & 0xFFu)
    ) / 255.0f;
}

inline float sampleGrid5x7(uint maskLow, uint maskHigh, int col, int row) {
    if (col < 0 || col >= 5 || row < 0 || row >= 7) {
        return 0.0f;
    }
    const uint bitIdx = uint(row * 5 + col);
    if (bitIdx < 32u) {
        return ((maskLow >> bitIdx) & 1u) != 0u ? 1.0f : 0.0f;
    }
    return ((maskHigh >> (bitIdx - 32u)) & 1u) != 0u ? 1.0f : 0.0f;
}

vertex DiegeticGlyphVertexOut diegetic_text_vertex(
    device const DiegeticGlyphInstanceGPU* glyphs   [[buffer(0)]],
    constant DiegeticTextUniforms&         uniforms [[buffer(1)]],
    uint                                   vid      [[vertex_id]],
    uint                                   iid      [[instance_id]]
) {
    constexpr float2 quadCorners[6] = {
        float2(-0.5f, -0.5f), float2( 0.5f, -0.5f), float2(-0.5f,  0.5f),
        float2(-0.5f,  0.5f), float2( 0.5f, -0.5f), float2( 0.5f,  0.5f)
    };
    constexpr float2 quadUVs[6] = {
        float2(0.0f, 1.0f), float2(1.0f, 1.0f), float2(0.0f, 0.0f),
        float2(0.0f, 0.0f), float2(1.0f, 1.0f), float2(1.0f, 0.0f)
    };

    const DiegeticGlyphInstanceGPU g = glyphs[iid];
    const float2 corner = quadCorners[vid % 6];
    const float heightM = max(g.worldPosAndSize.w, 0.005f);
    const float widthM = heightM * (5.0f / 7.0f);
    const bool isBillboard = (g.glyphMeta.y & GSDX_GLYPH_BILLBOARD_BIT) != 0u;

    float4 clipPos;
    if (isBillboard) {
        const float4 centerClip = uniforms.viewProj * float4(g.worldPosAndSize.xyz, 1.0f);
        const float pxScale = clamp(heightM * 520.0f / max(centerClip.w, 0.25f), 8.0f, 36.0f);
        const float2 ndcOffset = float2(
            corner.x * pxScale * (5.0f / 7.0f) * 2.0f / max(uniforms.viewportSize.x, 1.0f),
            corner.y * pxScale * 2.0f / max(uniforms.viewportSize.y, 1.0f)
        );
        clipPos = centerClip + float4(ndcOffset * max(centerClip.w, 1e-4f), 0.0f, 0.0f);
    } else {
        const float az = as_type<float>(g.glyphMeta.w);
        const float3 rightAxis = float3(cos(az), 0.0f, sin(az));
        const float3 upAxis = float3(0.0f, 1.0f, 0.0f);
        const float3 worldPos = g.worldPosAndSize.xyz
            + rightAxis * (corner.x * widthM)
            + upAxis * (corner.y * heightM);
        clipPos = uniforms.viewProj * float4(worldPos, 1.0f);
    }

    DiegeticGlyphVertexOut out;
    out.position = clipPos;
    out.uv = quadUVs[vid % 6];
    out.color = unpackRGBA8(g.glyphMeta.z);
    out.maskLow = g.glyphMeta.x;
    out.maskHigh = g.glyphMeta.y & 0x7u;
    out.verifiedFlag = (g.glyphMeta.y & GSDX_GLYPH_VERIFIED_BIT) != 0u ? 1u : 0u;
    return out;
}

fragment float4 diegetic_text_fragment(DiegeticGlyphVertexOut in [[stage_in]]) {
    // Amostragem bilinear suavizada na grade 5×7 para anti-aliasing diegético limpo
    const float gx = in.uv.x * 5.0f - 0.5f;
    const float gy = in.uv.y * 7.0f - 0.5f;

    const int x0 = int(floor(gx));
    const int y0 = int(floor(gy));
    const float fx = fract(gx);
    const float fy = fract(gy);

    const float s00 = sampleGrid5x7(in.maskLow, in.maskHigh, x0,     y0);
    const float s10 = sampleGrid5x7(in.maskLow, in.maskHigh, x0 + 1, y0);
    const float s01 = sampleGrid5x7(in.maskLow, in.maskHigh, x0,     y0 + 1);
    const float s11 = sampleGrid5x7(in.maskLow, in.maskHigh, x0 + 1, y0 + 1);

    const float coverage = mix(mix(s00, s10, fx), mix(s01, s11, fx), fy);
    const float alphaEdge = smoothstep(0.28f, 0.62f, coverage);
    if (alphaEdge < 0.02f) {
        discard_fragment();
    }

    const float halo = smoothstep(0.10f, 0.45f, coverage) * 0.25f;
    const float3 rgb = in.color.rgb * (0.95f + halo);
    const float alpha = clamp(alphaEdge * in.color.a, 0.0f, 1.0f);
    return float4(rgb, alpha);
}
