// Arboris AI OS — Clean-Room MSL Shader (Apache 2.0 / MIT)
// Splat2D3D4D.metal: Frustum culling + rasterização de GsdxSplat24B (24 B) com Envelope Probabilístico Truthmode.

#include <metal_stdlib>
using namespace metal;

constant ushort GSDX_TRUTHMODE_PROBABILISTIC_BIT = 0x8000u;
constant ushort GSDX_FP16_MAGNITUDE_MASK         = 0x7FFFu;

// Layout binário idêntico a GsdxSplat24B em GSDXOmniABI.h (24 bytes exatos, zero padding oculto).
struct GsdxSplat24BGPU {
    packed_float3 pos_xyz;
    ushort        scale_fp16[3];
    uchar         rot_oct[2];
    uchar         rgba_sh0[4];
};

static_assert(sizeof(GsdxSplat24BGPU) == 24, "GsdxSplat24BGPU deve manter 24 bytes exatos");

struct SplatFrameUniforms {
    float4x4 viewProj;
    float4   frustumPlanes[6];
    float2   viewportSize;
    float    truthmodeU95Mm;
    float    temporalPhase;
    uint     splatCount;
    uint     flags;
};

struct ProjectedSplat {
    float4 clipPos;
    float4 color;
    float2 screenRadiusPx;
    uint   probabilisticEnvelope;
    float  uncertaintyMm;
};

struct DrawCounter {
    atomic_uint visibleCount;
};

inline half decodeScaleMagnitude(ushort rawBits) {
    return as_type<half>(ushort(rawBits & GSDX_FP16_MAGNITUDE_MASK));
}

inline bool sphereInFrustum(float3 center, float radius, constant float4 planes[6]) {
    for (uint i = 0; i < 6; ++i) {
        float dist = dot(planes[i].xyz, center) + planes[i].w;
        if (dist < -radius) {
            return false;
        }
    }
    return true;
}

kernel void gsdx_splat_cull_and_project(
    device const GsdxSplat24BGPU* splats    [[buffer(0)]],
    device ProjectedSplat*        visible   [[buffer(1)]],
    device DrawCounter*           counter   [[buffer(2)]],
    constant SplatFrameUniforms&  uniforms  [[buffer(3)]],
    uint                          gid       [[thread_position_in_grid]]
) {
    if (gid >= uniforms.splatCount) {
        return;
    }

    const GsdxSplat24BGPU s = splats[gid];
    const float3 worldPos = float3(s.pos_xyz[0], s.pos_xyz[1], s.pos_xyz[2]);

    // Bit 15 de scale_fp16[0] transporta o flag Truthmode de envelope probabilístico sem alterar os 24 B.
    const bool isProbabilistic = (s.scale_fp16[0] & GSDX_TRUTHMODE_PROBABILISTIC_BIT) != 0u;
    const float sx = max(float(decodeScaleMagnitude(s.scale_fp16[0])), 1e-4f);
    const float sy = max(float(decodeScaleMagnitude(s.scale_fp16[1])), 1e-4f);
    const float sz = max(float(decodeScaleMagnitude(s.scale_fp16[2])), 1e-4f);
    const float boundRadius = max(sx, max(sy, sz));

    if (!sphereInFrustum(worldPos, boundRadius, uniforms.frustumPlanes)) {
        return;
    }

    const float4 clipPos = uniforms.viewProj * float4(worldPos, 1.0f);
    if (clipPos.w <= 1e-4f) {
        return;
    }

    const float invW = 1.0f / clipPos.w;
    const float basePx = clamp(boundRadius * invW * uniforms.viewportSize.y * 0.5f, 1.0f, 128.0f);
    const float expandedPx = isProbabilistic ? basePx * 1.35f : basePx;

    const uint slot = atomic_fetch_add_explicit(&counter->visibleCount, 1u, memory_order_relaxed);
    ProjectedSplat out;
    out.clipPos = clipPos;
    out.color = float4(s.rgba_sh0[0], s.rgba_sh0[1], s.rgba_sh0[2], s.rgba_sh0[3]) / 255.0f;
    out.screenRadiusPx = float2(expandedPx, expandedPx);
    out.probabilisticEnvelope = isProbabilistic ? 1u : 0u;
    out.uncertaintyMm = uniforms.truthmodeU95Mm;
    visible[slot] = out;
}

struct SplatVertexOut {
    float4 position [[position]];
    float4 color;
    float2 localUV;
    uint   probabilisticEnvelope [[flat]];
};

vertex SplatVertexOut gsdx_splat_vertex(
    device const ProjectedSplat* visible  [[buffer(0)]],
    constant SplatFrameUniforms& uniforms [[buffer(1)]],
    uint                         vid      [[vertex_id]],
    uint                         iid      [[instance_id]]
) {
    constexpr float2 quadCorners[6] = {
        float2(-1.0f, -1.0f), float2( 1.0f, -1.0f), float2(-1.0f,  1.0f),
        float2(-1.0f,  1.0f), float2( 1.0f, -1.0f), float2( 1.0f,  1.0f)
    };

    const ProjectedSplat s = visible[iid];
    const float2 corner = quadCorners[vid % 6];
    const float2 ndcOffset = (corner * s.screenRadiusPx * 2.0f) / max(uniforms.viewportSize, float2(1.0f));

    SplatVertexOut out;
    out.position = s.clipPos + float4(ndcOffset * s.clipPos.w, 0.0f, 0.0f);
    out.color = s.color;
    out.localUV = corner;
    out.probabilisticEnvelope = s.probabilisticEnvelope;
    return out;
}

fragment float4 gsdx_splat_fragment(SplatVertexOut in [[stage_in]]) {
    const float r2 = dot(in.localUV, in.localUV);
    if (r2 > 1.0f) {
        discard_fragment();
    }

    if (in.probabilisticEnvelope != 0u) {
        // Envelope probabilístico Truthmode: casca estocástica translúcida (nunca forja solidez determinística).
        const float r = sqrt(r2);
        const float shell = exp(-pow((r - 0.72f) / 0.18f, 2.0f));
        const float coreMist = exp(-2.5f * r2) * 0.25f;
        const float alpha = clamp((shell * 0.55f + coreMist) * in.color.a, 0.0f, 0.75f);
        const float3 truthTint = mix(in.color.rgb, float3(0.32f, 0.78f, 0.96f), 0.45f);
        return float4(truthTint * alpha, alpha);
    }

    // Kernel Gaussiano determinístico limpo (confiança >= 0.95).
    const float weight = exp(-3.5f * r2);
    const float alpha = clamp(weight * in.color.a, 0.0f, 1.0f);
    return float4(in.color.rgb * alpha, alpha);
}
