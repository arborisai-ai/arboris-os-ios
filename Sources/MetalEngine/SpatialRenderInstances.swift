import Foundation

/// Instância GPU alinhada em 16 B (48 bytes exatos) de um painel magnético curvo (`CB-01..CB-06`),
/// espelhando `PlatenRenderInstanceGPU` em `MagneticPlatensAndAnchors.metal`.
public struct PlatenRenderInstanceGPU: Sendable, Equatable {
    /// `xyz = worldPosition`, `w = curvatureRadiusMeters`.
    public var worldPosAndRadius: SIMD4<Float>
    /// `x = azimuthRadians`, `y = elevationRadians`, `z = magneticAttractionStrength`, `w = platenIndex (0..5)`.
    public var anglesAndAttraction: SIMD4<Float>
    /// Cor bioluminescente Sellmeier da borda curvilínea RGBA.
    public var borderColorAlpha: SIMD4<Float>

    public init(
        worldPosAndRadius: SIMD4<Float>,
        anglesAndAttraction: SIMD4<Float>,
        borderColorAlpha: SIMD4<Float>
    ) {
        self.worldPosAndRadius = worldPosAndRadius
        self.anglesAndAttraction = anglesAndAttraction
        self.borderColorAlpha = borderColorAlpha
    }

    /// Cor bioluminescente canônica por índice de painel `CB-01..CB-06`.
    public static func borderColor(forPlatenIndex index: Int) -> SIMD4<Float> {
        switch index {
        case 0: return SIMD4<Float>(0.20, 0.88, 0.82, 0.90) // CB-01 Captura Truthmode
        case 1: return SIMD4<Float>(0.34, 0.78, 0.98, 0.90) // CB-02 Metrologia / BOM
        case 2: return SIMD4<Float>(0.58, 0.62, 0.98, 0.90) // CB-03 Lente Universal
        case 3: return SIMD4<Float>(0.24, 0.86, 0.56, 0.90) // CB-04 Pesquisa MCP
        case 4: return SIMD4<Float>(0.94, 0.72, 0.28, 0.90) // CB-05 Second Brain
        default: return SIMD4<Float>(0.96, 0.48, 0.34, 0.90) // CB-06 Construção / Exportação
        }
    }
}

/// Instância GPU alinhada em 16 B (32 bytes exatos) de uma âncora 3D do `SecondBrainStore`,
/// espelhando `BrainAnchorGPU` em `MagneticPlatensAndAnchors.metal`.
public struct BrainAnchorGPU: Sendable, Equatable {
    /// `xyz = anchorXYZ`, `w = truthmodeWeight (1.0 verificado, 0.5 probabilístico)`.
    public var worldPosAndConfidence: SIMD4<Float>
    /// `rgb = cor distinta por categoria`, `w = código numérico da categoria (0..5)`.
    public var categoryColorAndCode: SIMD4<Float>

    public init(
        worldPosAndConfidence: SIMD4<Float>,
        categoryColorAndCode: SIMD4<Float>
    ) {
        self.worldPosAndConfidence = worldPosAndConfidence
        self.categoryColorAndCode = categoryColorAndCode
    }

    /// Cor translúcida canônica por código de categoria (`0=plant, 1=animal, 2=soil, 3=structure, 4=object, 5=scenario`).
    public static func colorAndCode(forCategoryCode code: Int) -> SIMD4<Float> {
        switch code {
        case 0: return SIMD4<Float>(0.18, 0.88, 0.44, 0.0) // plant
        case 1: return SIMD4<Float>(0.98, 0.68, 0.20, 1.0) // animal
        case 2: return SIMD4<Float>(0.80, 0.48, 0.26, 2.0) // soil
        case 3: return SIMD4<Float>(0.22, 0.76, 0.96, 3.0) // structure
        case 4: return SIMD4<Float>(0.76, 0.66, 0.98, 4.0) // object
        default: return SIMD4<Float>(0.30, 0.60, 0.88, 5.0) // scenario
        }
    }
}
