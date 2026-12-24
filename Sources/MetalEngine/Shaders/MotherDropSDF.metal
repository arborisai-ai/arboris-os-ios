// Arboris AI OS — Clean-Room MSL Shader (Apache 2.0 / MIT)
// MotherDropSDF.metal: Gota-Mãe Heptacamada (C1–C7) na base ao alcance do polegar
// + Dock Líquido magnético com smooth-min polinomial de Quílez e preservação volumétrica.

#include <metal_stdlib>
using namespace metal;

struct MotherDropUniforms {
    float2 viewportSize;
    float2 thumbAnchorNDC;      // Base da viewport ao alcance do polegar (ex: 0.0, -0.78)
    float  dropRadiusNDC;       // Raio base da Gota-Mãe
    float  dockExpansion;       // [0.0 em ST0/ST4 .. 1.0 em ST2/ST6]
    float  smoothK;             // Parâmetro k do smooth-min de Quílez
    float  timeSeconds;
    float  truthmodeConfidence; // [0.0 .. 1.0]
    uint   fsmState;            // ST0..ST8
    uint   activeCapsuleCount;  // 0..6 cápsulas no Dock Líquido
    float2 capsuleOffsetsNDC[6];
};

// Smooth-min polinomial de Íñigo Quílez (C1 contínuo) com retorno do fator de mistura h.
inline float2 smin_poly(float a, float b, float k) {
    const float safeK = max(k, 1e-4f);
    const float h = max(safeK - abs(a - b), 0.0f) / safeK;
    const float blend = h * h * safeK * 0.25f;
    return float2(min(a, b) - blend, h);
}

// Preservação volumétrica aproximada na coalescência de gotas 2D/3D (compensa o estreitamento do menisco).
inline float volumetric_smin(float dDrop, float dCapsule, float k, thread float& outBlend) {
    const float2 res = smin_poly(dDrop, dCapsule, k);
    outBlend = res.y;
    const float volumeLift = res.y * res.y * k * 0.08f;
    return res.x - volumeLift;
}

inline float sdCircle(float2 p, float r) {
    return length(p) - r;
}

struct FullscreenVertexOut {
    float4 position [[position]];
    float2 ndc;
};

vertex FullscreenVertexOut mother_drop_vertex(uint vid [[vertex_id]]) {
    constexpr float2 verts[3] = {
        float2(-1.0f, -1.0f),
        float2( 3.0f, -1.0f),
        float2(-1.0f,  3.0f)
    };
    FullscreenVertexOut out;
    out.position = float4(verts[vid % 3], 0.0f, 1.0f);
    out.ndc = verts[vid % 3];
    return out;
}

fragment float4 mother_drop_sdf_fragment(
    FullscreenVertexOut         in       [[stage_in]],
    constant MotherDropUniforms& u       [[buffer(0)]]
) {
    const float aspect = u.viewportSize.x / max(u.viewportSize.y, 1.0f);
    float2 p = in.ndc - u.thumbAnchorNDC;
    p.x *= aspect;

    // Respiração cinética sutil (quase imóvel em ST0/ST4, pulso ativo em ST1..ST8)
    const float breathAmp = (u.fsmState == 0u || u.fsmState == 4u) ? 0.002f : 0.008f;
    const float baseR = u.dropRadiusNDC * (1.0f + breathAmp * sin(u.timeSeconds * 2.4f));
    float d = sdCircle(p, baseR);

    // Coalescência magnética do Dock Líquido com preservação volumétrica
    float maxBlend = 0.0f;
    const uint count = min(u.activeCapsuleCount, 6u);
    for (uint i = 0; i < count; ++i) {
        float2 cOffset = u.capsuleOffsetsNDC[i] * u.dockExpansion;
        cOffset.x *= aspect;
        const float dCap = sdCircle(p - cOffset, baseR * 0.52f * max(u.dockExpansion, 0.01f));
        float h = 0.0f;
        d = volumetric_smin(d, dCap, u.smoothK * u.dockExpansion + 0.002f, h);
        maxBlend = max(maxBlend, h);
    }

    // Heptacamada C1–C7 (renderizada puramente no Viewport 3D — 0% HUD 2D)
    const float aa = 2.0f / max(u.viewportSize.y, 1.0f);
    const float rNorm = clamp(-d / max(baseR, 1e-4f), 0.0f, 1.0f);

    // C1: Núcleo Foveal
    const float c1Core = smoothstep(0.55f, 0.95f, rNorm);
    // C2: Manto de Intenção
    const float c2Mantle = smoothstep(0.18f, 0.72f, rNorm);
    // C3: Camada Háptica/Acústica (anel harmônico interno)
    const float c3Haptic = exp(-pow((rNorm - 0.42f) / 0.11f, 2.0f));
    // C4: Menisco de Tensão Superficial (borda líquida)
    const float c4Meniscus = exp(-pow(d / max(baseR * 0.09f, aa), 2.0f));
    // C5: Refração Fresnel / Caustics
    const float c5Fresnel = pow(clamp(1.0f - rNorm, 0.0f, 1.0f), 2.6f) * smoothstep(aa, -aa, d);
    // C6: Halo Truthmode U95 (ciano determinístico >= 0.95, âmbar probabilístico < 0.95)
    const float3 truthColor = (u.truthmodeConfidence >= 0.95f)
        ? float3(0.24f, 0.88f, 0.82f)
        : float3(0.98f, 0.68f, 0.22f);
    const float c6TruthHalo = exp(-pow((d - baseR * 0.10f) / max(baseR * 0.16f, aa), 2.0f)) * 0.65f;
    // C7: Aura Magnética do Dock Líquido
    const float c7DockAura = exp(-max(d, 0.0f) / max(baseR * 0.45f, aa)) * (0.18f + 0.35f * maxBlend);

    const float insideMask = smoothstep(aa, -aa, d);
    float3 bodyColor = mix(float3(0.06f, 0.11f, 0.18f), float3(0.16f, 0.46f, 0.62f), c2Mantle);
    bodyColor += float3(0.65f, 0.92f, 1.0f) * c1Core * 0.55f;
    bodyColor += float3(0.30f, 0.80f, 0.95f) * c3Haptic * 0.28f;
    bodyColor += float3(0.88f, 0.96f, 1.0f) * (c4Meniscus * 0.50f + c5Fresnel * 0.42f);

    float3 finalRGB = bodyColor * insideMask + truthColor * (c6TruthHalo + c7DockAura);
    float finalAlpha = clamp(insideMask * 0.92f + c4Meniscus * 0.55f + c6TruthHalo * 0.45f + c7DockAura * 0.35f, 0.0f, 1.0f);

    if (finalAlpha < 0.004f) {
        discard_fragment();
    }
    return float4(finalRGB, finalAlpha);
}
