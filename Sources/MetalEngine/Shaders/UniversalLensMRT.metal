// Arboris AI OS — Clean-Room MSL Shader (Apache 2.0 / MIT)
// UniversalLensMRT.metal: Pipeline Multi-Render Target (MRT) em passo único (4 targets simultâneos)
// controlado por receita de pesos normalizados da Lente Universal (sem re-amostragem).

#include <metal_stdlib>
using namespace metal;

struct UniversalLensUniforms {
    float4x4 viewProj;
    float    weightBioMedical;     // LN-01
    float    weightBotanySoil;     // LN-02
    float    weightMineralogy;     // LN-03
    float    weightNDTCAD;         // LN-04
    float    weightEMThermal;      // LN-05
    float    weightSkill;          // Lente SKILL sintetizada em runtime
    float4   skillSpectralBands;   // Bandas espectrais da lente SKILL ativa
    uint     activeLensRecipeHash; // FNV-1a 32-bit sincronizado com GsdxHeaderV10Omni
    float    truthmodeConfidence;  // [0.0 .. 1.0]
};

struct UniversalLensVertexIn {
    float3 position       [[attribute(0)]];
    float3 normal         [[attribute(1)]];
    float4 baseColor      [[attribute(2)]];
    float4 physicalScalar [[attribute(3)]]; // x=thermal, y=ndvi/botany, z=density/mineral, w=ndtStress
    uint   semanticClass  [[attribute(4)]];
};

struct UniversalLensVertexOut {
    float4 position       [[position]];
    float3 worldNormal;
    float4 baseColor;
    float4 physicalScalar;
    uint   semanticClass  [[flat]];
};

// 4 Render Targets simultâneos em passo único (zero re-amostragem de geometria)
struct UniversalLensMRTOut {
    float4 pbrBase         [[color(0)]]; // Target 0: PBR Base (Albedo + Opacidade)
    float4 normalRoughness [[color(1)]]; // Target 1: Normais normalizadas + Rugosidade
    float4 physicalField   [[color(2)]]; // Target 2: Campo Escalar Físico / Térmico / Espectral
    float4 semanticMask    [[color(3)]]; // Target 3: Máscara Semântica + Confiança Truthmode
};

inline float3 thermalRamp(float t) {
    const float v = clamp(t, 0.0f, 1.0f);
    return float3(
        smoothstep(0.35f, 0.85f, v),
        smoothstep(0.10f, 0.55f, v) * (1.0f - 0.35f * smoothstep(0.75f, 1.0f, v)),
        1.0f - smoothstep(0.25f, 0.70f, v)
    );
}

vertex UniversalLensVertexOut universal_lens_mrt_vertex(
    UniversalLensVertexIn           in [[stage_in]],
    constant UniversalLensUniforms& u  [[buffer(1)]]
) {
    UniversalLensVertexOut out;
    out.position = u.viewProj * float4(in.position, 1.0f);
    out.worldNormal = normalize(in.normal);
    out.baseColor = in.baseColor;
    out.physicalScalar = in.physicalScalar;
    out.semanticClass = in.semanticClass;
    return out;
}

fragment UniversalLensMRTOut universal_lens_mrt_fragment(
    UniversalLensVertexOut          in [[stage_in]],
    constant UniversalLensUniforms& u  [[buffer(0)]]
) {
    const float3 n = normalize(in.worldNormal);

    // Avalia contribuições físicas simultâneas controladas pela receita normalizada
    const float3 bioField     = float3(0.92f, 0.32f, 0.42f) * clamp(in.physicalScalar.x, 0.0f, 1.0f);
    const float3 botanyField  = mix(float3(0.42f, 0.28f, 0.16f), float3(0.18f, 0.78f, 0.36f), clamp(in.physicalScalar.y, 0.0f, 1.0f));
    const float3 mineralField = mix(float3(0.35f, 0.40f, 0.52f), float3(0.88f, 0.72f, 0.28f), clamp(in.physicalScalar.z, 0.0f, 1.0f));
    const float3 ndtField     = mix(float3(0.18f, 0.64f, 0.90f), float3(0.98f, 0.22f, 0.18f), clamp(in.physicalScalar.w, 0.0f, 1.0f));
    const float3 emField      = thermalRamp(in.physicalScalar.x);
    const float  skillResponse = clamp(dot(in.physicalScalar, u.skillSpectralBands), 0.0f, 1.0f);
    const float3 skillField   = mix(float3(0.24f, 0.30f, 0.78f), float3(0.30f, 0.96f, 0.84f), skillResponse);

    const float3 blendedField = bioField     * u.weightBioMedical
                              + botanyField  * u.weightBotanySoil
                              + mineralField * u.weightMineralogy
                              + ndtField     * u.weightNDTCAD
                              + emField      * u.weightEMThermal
                              + skillField   * u.weightSkill;

    const float roughness = clamp(0.25f + 0.55f * (1.0f - in.physicalScalar.z), 0.04f, 1.0f);
    const float semanticNorm = float(in.semanticClass & 0xFFu) / 255.0f;
    const float isDeterministic = (u.truthmodeConfidence >= 0.95f) ? 1.0f : 0.0f;

    UniversalLensMRTOut out;
    out.pbrBase = in.baseColor;
    out.normalRoughness = float4(n * 0.5f + 0.5f, roughness);
    out.physicalField = float4(blendedField, u.truthmodeConfidence);
    out.semanticMask = float4(semanticNorm, u.weightSkill, isDeterministic, float(u.activeLensRecipeHash & 0xFFu) / 255.0f);
    return out;
}
