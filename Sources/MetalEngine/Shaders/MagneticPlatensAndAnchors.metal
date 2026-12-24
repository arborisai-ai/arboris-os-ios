// Arboris AI OS — Clean-Room MSL Shader (Apache 2.0 / MIT)
// MagneticPlatensAndAnchors.metal: Projeção 3D dos painéis magnéticos curvos Sellmeier (CB-01..CB-06)
// e beacons/âncoras translúcidas do SecondBrainStore (0% HUD 2D).

#include <metal_stdlib>
using namespace metal;

// Struct GPU alinhada em 16 B (48 bytes exatos) — espelha PlatenRenderInstanceGPU em Swift.
struct PlatenRenderInstanceGPU {
    float4 worldPosAndRadius;   // xyz = worldPosition, w = curvatureRadiusMeters
    float4 anglesAndAttraction; // x = azimuthRad, y = elevationRad, z = attraction, w = platenIndex
    float4 borderColorAlpha;    // rgba = cor bioluminescente da borda Sellmeier
};

// Struct GPU alinhada em 16 B (32 bytes exatos) — espelha BrainAnchorGPU em Swift.
struct BrainAnchorGPU {
    float4 worldPosAndConfidence; // xyz = anchorXYZ, w = confidenceWeight
    float4 categoryColorAndCode;  // rgb = cor por categoria, w = categoryCode (0..5)
};

static_assert(sizeof(PlatenRenderInstanceGPU) == 48, "PlatenRenderInstanceGPU deve ter 48 bytes (alinhado 16 B)");
static_assert(sizeof(BrainAnchorGPU) == 32, "BrainAnchorGPU deve ter 32 bytes (alinhado 16 B)");

struct PlatenSceneUniforms {
    float4x4 viewProj;
    float2   viewportSize;
    float    timeSeconds;
    uint     activePlatenCount;
    uint     activeAnchorCount;
    uint     pad0;
    uint     pad1;
    uint     pad2;
};

// MARK: - Painéis Magnéticos Curvos Sellmeier (CB-01..CB-06)

struct PlatenVertexOut {
    float4 position [[position]];
    float2 localUV;
    float4 borderColor;
    float  attraction;
};

vertex PlatenVertexOut magnetic_platen_vertex(
    device const PlatenRenderInstanceGPU* platens  [[buffer(0)]],
    constant PlatenSceneUniforms&         uniforms [[buffer(1)]],
    uint                                  vid      [[vertex_id]],
    uint                                  iid      [[instance_id]]
) {
    constexpr float2 quadCorners[6] = {
        float2(-1.0f, -1.0f), float2( 1.0f, -1.0f), float2(-1.0f,  1.0f),
        float2(-1.0f,  1.0f), float2( 1.0f, -1.0f), float2( 1.0f,  1.0f)
    };

    const PlatenRenderInstanceGPU p = platens[iid];
    const float2 corner = quadCorners[vid % 6];

    // Curvatura cilíndrica sutil no espaço 3D baseada no raio ergonômico VAC
    const float halfWidth = 0.24f;
    const float halfHeight = 0.15f;
    const float radius = max(p.worldPosAndRadius.w, 0.5f);
    const float localX = corner.x * halfWidth;
    const float localY = corner.y * halfHeight;
    const float curveSagZ = (localX * localX) / (2.0f * radius);

    const float az = p.anglesAndAttraction.x;
    const float cosAz = cos(az);
    const float sinAz = sin(az);
    const float3 rightAxis = float3(cosAz, 0.0f, sinAz);
    const float3 upAxis = float3(0.0f, 1.0f, 0.0f);
    const float3 normalAxis = float3(-sinAz, 0.0f, cosAz);

    const float3 worldPos = p.worldPosAndRadius.xyz
        + rightAxis * localX
        + upAxis * localY
        + normalAxis * curveSagZ;

    PlatenVertexOut out;
    out.position = uniforms.viewProj * float4(worldPos, 1.0f);
    out.localUV = corner;
    out.borderColor = p.borderColorAlpha;
    out.attraction = p.anglesAndAttraction.z;
    return out;
}

fragment float4 magnetic_platen_fragment(
    PlatenVertexOut               in       [[stage_in]],
    constant PlatenSceneUniforms& uniforms [[buffer(0)]]
) {
    // Retângulo arredondado SDF no espaço local do painel curvo
    const float2 q = abs(in.localUV) - float2(0.86f, 0.80f);
    const float sd = length(max(q, 0.0f)) + min(max(q.x, q.y), 0.0f) - 0.12f;
    if (sd > 0.04f) {
        discard_fragment();
    }

    // Dispersão Sellmeier sutil na borda bioluminescente
    const float pulse = 0.88f + 0.12f * sin(uniforms.timeSeconds * 3.0f + in.localUV.x * 2.5f);
    const float edgeGlow = exp(-pow(sd / 0.022f, 2.0f)) * pulse;
    const float3 sellmeierShift = float3(
        in.borderColor.r * (1.0f + 0.08f * in.localUV.x),
        in.borderColor.g,
        in.borderColor.b * (1.0f - 0.08f * in.localUV.x)
    );

    const float interiorMask = smoothstep(0.01f, -0.02f, sd);
    const float3 glassTint = mix(float3(0.05f, 0.09f, 0.14f), sellmeierShift, 0.18f);
    const float3 rgb = glassTint * interiorMask + sellmeierShift * edgeGlow * 0.95f;
    const float alpha = clamp((interiorMask * 0.28f + edgeGlow * 0.72f) * max(in.attraction, 0.25f) * in.borderColor.a, 0.0f, 0.92f);

    return float4(rgb, alpha);
}

// MARK: - Âncoras / Beacons 3D do SecondBrainStore

struct AnchorVertexOut {
    float4 position [[position]];
    float2 localUV;
    float3 categoryColor;
    float  confidenceWeight;
};

vertex AnchorVertexOut brain_anchor_vertex(
    device const BrainAnchorGPU*  anchors  [[buffer(0)]],
    constant PlatenSceneUniforms& uniforms [[buffer(1)]],
    uint                          vid      [[vertex_id]],
    uint                          iid      [[instance_id]]
) {
    constexpr float2 quadCorners[6] = {
        float2(-1.0f, -1.0f), float2( 1.0f, -1.0f), float2(-1.0f,  1.0f),
        float2(-1.0f,  1.0f), float2( 1.0f, -1.0f), float2( 1.0f,  1.0f)
    };

    const BrainAnchorGPU a = anchors[iid];
    const float2 corner = quadCorners[vid % 6];
    const float4 clipCenter = uniforms.viewProj * float4(a.worldPosAndConfidence.xyz, 1.0f);

    const float beaconPx = 22.0f;
    const float2 ndcOffset = (corner * beaconPx * 2.0f) / max(uniforms.viewportSize, float2(1.0f));

    AnchorVertexOut out;
    out.position = clipCenter + float4(ndcOffset * max(clipCenter.w, 1e-4f), 0.0f, 0.0f);
    out.localUV = corner;
    out.categoryColor = a.categoryColorAndCode.rgb;
    out.confidenceWeight = a.worldPosAndConfidence.w;
    return out;
}

fragment float4 brain_anchor_fragment(
    AnchorVertexOut               in       [[stage_in]],
    constant PlatenSceneUniforms& uniforms [[buffer(0)]]
) {
    const float r = length(in.localUV);
    if (r > 1.0f) {
        discard_fragment();
    }

    // Beacon translúcido em losango + anel orbital de confiança Truthmode
    const float diamond = abs(in.localUV.x) + abs(in.localUV.y);
    const float core = smoothstep(0.45f, 0.12f, diamond);
    const float pulse = 0.80f + 0.20f * sin(uniforms.timeSeconds * 3.6f);
    const float ring = exp(-pow((r - 0.72f) / 0.10f, 2.0f)) * pulse;

    const float3 rgb = in.categoryColor * (core * 0.95f + ring * 0.70f);
    const float alpha = clamp((core * 0.65f + ring * 0.50f) * clamp(in.confidenceWeight, 0.35f, 1.0f), 0.0f, 0.85f);
    return float4(rgb, alpha);
}
