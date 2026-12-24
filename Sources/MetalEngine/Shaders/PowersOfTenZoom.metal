// Arboris AI OS — Clean-Room MSL Shader (Apache 2.0 / MIT)
// PowersOfTenZoom.metal: Transição contínua de escala (10^-9 m atômico a 10^+11 m celestial)
// com fade semântico suave entre regimes e envelope probabilístico Truthmode (< 0.95).

#include <metal_stdlib>
using namespace metal;

struct PowersOfTenUniforms {
    float2 viewportSize;
    float  scaleExponentM;          // [-9.0 .. +11.0], sincronizado com GsdxHeaderV10Omni.scale_exponent_m
    float  transitionWidthDecades;  // Largura suave do cross-fade semântico em décadas
    float  truthmodeConfidence;     // [0.0 .. 1.0]
    float4 j2000QuatWXYZ;           // Orientação celestial J2000 acoplada em regime >= 5.0
    uint   regimeID;                // 0=atomic, 1=micro, 2=objectAR, 3=arch, 4=planetary, 5=celestial
    uint   hasCelestialLock;        // 1=lock válido, 0=envelope probabilístico Truthmode
};

struct ZoomVertexOut {
    float4 position [[position]];
    float2 ndc;
};

inline float regimeWeight(float expM, float center, float halfWidth) {
    const float d = abs(expM - center);
    return 1.0f - smoothstep(halfWidth * 0.65f, halfWidth * 1.35f, d);
}

vertex ZoomVertexOut powers_of_ten_vertex(uint vid [[vertex_id]]) {
    constexpr float2 verts[3] = {
        float2(-1.0f, -1.0f),
        float2( 3.0f, -1.0f),
        float2(-1.0f,  3.0f)
    };
    ZoomVertexOut out;
    out.position = float4(verts[vid % 3], 0.0f, 1.0f);
    out.ndc = verts[vid % 3];
    return out;
}

fragment float4 powers_of_ten_fragment(
    ZoomVertexOut               in [[stage_in]],
    constant PowersOfTenUniforms& u [[buffer(0)]]
) {
    const float aspect = u.viewportSize.x / max(u.viewportSize.y, 1.0f);
    const float2 p = float2(in.ndc.x * aspect, in.ndc.y);
    const float r = length(p);

    const float expM = clamp(u.scaleExponentM, -9.0f, 11.0f);
    const float width = max(u.transitionWidthDecades, 0.5f);

    // Pesos semânticos suaves entre os 6 regimes contínuos
    const float wAtomic = regimeWeight(expM, -7.5f, 1.5f + width);
    const float wMicro  = regimeWeight(expM, -4.0f, 2.0f + width);
    const float wObject = regimeWeight(expM, -0.5f, 1.5f + width);
    const float wArch   = regimeWeight(expM,  3.0f, 2.0f + width);
    const float wPlanet = regimeWeight(expM,  6.5f, 1.5f + width);
    const float wCelest = regimeWeight(expM,  9.5f, 1.5f + width);
    const float wSum = max(wAtomic + wMicro + wObject + wArch + wPlanet + wCelest, 1e-4f);

    // Paleta semântica espacial contínua por década
    const float3 colAtomic = float3(0.36f, 0.78f, 0.98f);
    const float3 colMicro  = float3(0.22f, 0.86f, 0.68f);
    const float3 colObject = float3(0.74f, 0.84f, 0.90f);
    const float3 colArch   = float3(0.88f, 0.74f, 0.42f);
    const float3 colPlanet = float3(0.28f, 0.58f, 0.94f);
    const float3 colCelest = float3(0.62f, 0.50f, 0.96f);

    const float3 regimeTint = (colAtomic * wAtomic
                             + colMicro  * wMicro
                             + colObject * wObject
                             + colArch   * wArch
                             + colPlanet * wPlanet
                             + colCelest * wCelest) / wSum;

    // Anéis logarítmicos contínuos (fase fracionária da década)
    const float fracDecade = fract(expM + 20.0f);
    const float ringPhase = fract(log2(max(r, 1e-3f)) - fracDecade);
    const float gridRing = exp(-pow((ringPhase - 0.5f) / 0.045f, 2.0f)) * 0.24f;

    // Envelope probabilístico Truthmode quando confiança < 0.95 ou regime celestial sem lock J2000
    const bool celestialCoupled = (expM >= 5.0f);
    const bool probabilistic = (u.truthmodeConfidence < 0.95f) || (celestialCoupled && u.hasCelestialLock == 0u);

    float3 finalRGB = regimeTint * gridRing;
    float finalAlpha = gridRing;

    if (probabilistic) {
        const float envelopeShell = exp(-pow((r - 0.68f) / 0.09f, 2.0f)) * 0.50f;
        const float3 amberTruth = float3(0.98f, 0.68f, 0.22f);
        finalRGB = mix(finalRGB, amberTruth, 0.65f) + amberTruth * envelopeShell;
        finalAlpha = clamp(finalAlpha + envelopeShell, 0.0f, 0.78f);
    }

    return float4(finalRGB, finalAlpha);
}
