import Foundation
import MetalEngine
import SpatialUI

/// Resultado de empacotamento Heap Zero na `MetalArenaAllocator` com deslocamento em bytes
/// pronto para `setVertexBuffer(arenaMetalBuffer, offset: byteOffset, index: 0)`.
public struct PackedArenaSlice<Element> {
    public let buffer: UnsafeMutableBufferPointer<Element>
    public let byteOffset: Int

    public var count: Int {
        buffer.count
    }
}

/// Telemetria instantânea usada para gerar as linhas de texto 3D diegético nos painéis `CB-01..CB-06`.
public struct DiegeticTelemetrySnapshot: Sendable, Equatable {
    public let truthmodeU95Mm: Float
    public let truthmodeVerified: Bool
    public let activeLensLabel: String
    public let scaleExponentM: Float
    public let isCelestialCoupled: Bool
    public let hasCelestialLock: Bool
    public let gsdxSplatCount: UInt32
    public let gsdxCRC64Valid: Bool
    public let bomTotalVolumeCM3: Float
    public let bomTotalMassG: Float

    public init(
        truthmodeU95Mm: Float = 0.50,
        truthmodeVerified: Bool = true,
        activeLensLabel: String = "LN-04 NDT",
        scaleExponentM: Float = 0.0,
        isCelestialCoupled: Bool = false,
        hasCelestialLock: Bool = false,
        gsdxSplatCount: UInt32 = 0,
        gsdxCRC64Valid: Bool = true,
        bomTotalVolumeCM3: Float = 0.0,
        bomTotalMassG: Float = 0.0
    ) {
        self.truthmodeU95Mm = truthmodeU95Mm
        self.truthmodeVerified = truthmodeVerified
        self.activeLensLabel = activeLensLabel
        self.scaleExponentM = scaleExponentM
        self.isCelestialCoupled = isCelestialCoupled
        self.hasCelestialLock = hasCelestialLock
        self.gsdxSplatCount = gsdxSplatCount
        self.gsdxCRC64Valid = gsdxCRC64Valid
        self.bomTotalVolumeCM3 = bomTotalVolumeCM3
        self.bomTotalMassG = bomTotalMassG
    }
}

/// Empacotador Heap Zero (`0.00 B/frame`) para projeção 3D dos painéis `CB-01..CB-06`,
/// âncoras próximas do `SecondBrainStore` e texto/medidas diegéticas (`DiegeticGlyphInstanceGPU`)
/// diretamente na `MetalArenaAllocator`.
public enum SpatialScenePacker: Sendable {
    /// Empacota exclusivamente os painéis materializados (`0` instâncias em `ST0`/`ST4`)
    /// diretamente na `MetalArenaAllocator` alinhada em 64 B (múltiplo de 16 B),
    /// aplicando destaque bioluminescente sutil quando `selectedPlatenID` corresponder ao painel.
    public static func packActivePlatens(
        from system: MagneticPlatenSystem,
        selectedPlatenID: PlatenID? = nil,
        into arena: MetalArenaAllocator
    ) throws -> PackedArenaSlice<PlatenRenderInstanceGPU>? {
        let active = system.materializedPlatens
        guard !active.isEmpty else {
            return nil
        }

        let dst = try arena.allocate(count: active.count, as: PlatenRenderInstanceGPU.self)
        for (idx, platen) in active.enumerated() {
            let platenOrdinal = Self.ordinalIndex(for: platen.id)
            let isSelected = (platen.id == selectedPlatenID)
            let baseColor = PlatenRenderInstanceGPU.borderColor(forPlatenIndex: platenOrdinal)
            let borderColor = isSelected
                ? SIMD4<Float>(
                    min(1.0, baseColor.x * 1.25 + 0.12),
                    min(1.0, baseColor.y * 1.25 + 0.12),
                    min(1.0, baseColor.z * 1.25 + 0.12),
                    1.0
                )
                : baseColor
            let attraction = isSelected ? 1.0 : platen.magneticAttractionStrength

            dst[idx] = PlatenRenderInstanceGPU(
                worldPosAndRadius: SIMD4<Float>(
                    platen.worldPosition.x,
                    platen.worldPosition.y,
                    platen.worldPosition.z,
                    platen.curvatureRadiusMeters
                ),
                anglesAndAttraction: SIMD4<Float>(
                    platen.azimuthRadians,
                    platen.elevationRadians,
                    attraction,
                    Float(platenOrdinal)
                ),
                borderColorAlpha: borderColor
            )
        }

        guard let dstBase = dst.baseAddress else {
            return nil
        }
        let offset = Int(bitPattern: dstBase) - Int(bitPattern: arena.baseAddress)
        return PackedArenaSlice(buffer: dst, byteOffset: offset)
    }

    /// Empacota as âncoras 3D próximas do `SecondBrainStore` diretamente na `MetalArenaAllocator`,
    /// aplicando destaque visual sutil quando `selectedAnchorID` corresponder à âncora.
    public static func packNearbyAnchors(
        from store: SecondBrainStore,
        near origin: SIMD3<Float>,
        maxRadiusMeters: Float = 25.0,
        maxCount: Int = 128,
        selectedAnchorID: UUID? = nil,
        into arena: MetalArenaAllocator
    ) throws -> PackedArenaSlice<BrainAnchorGPU>? {
        let nearby = store.search(near: origin, maxRadiusMeters: maxRadiusMeters)
        let count = min(nearby.count, max(0, maxCount))
        guard count > 0 else {
            return nil
        }

        let dst = try arena.allocate(count: count, as: BrainAnchorGPU.self)
        for idx in 0..<count {
            let node = nearby[idx]
            let catCode = Self.categoryCode(for: node.category)
            let isSelected = (node.id == selectedAnchorID)
            let baseColor = BrainAnchorGPU.colorAndCode(forCategoryCode: catCode)
            let colorAndCode = isSelected
                ? SIMD4<Float>(
                    min(1.0, baseColor.x * 1.25 + 0.15),
                    min(1.0, baseColor.y * 1.25 + 0.15),
                    min(1.0, baseColor.z * 1.25 + 0.15),
                    baseColor.w
                )
                : baseColor

            dst[idx] = BrainAnchorGPU(
                worldPosAndConfidence: SIMD4<Float>(
                    node.anchorXYZ.x,
                    node.anchorXYZ.y,
                    node.anchorXYZ.z,
                    isSelected ? 1.0 : 0.78
                ),
                categoryColorAndCode: colorAndCode
            )
        }

        guard let dstBase = dst.baseAddress else {
            return nil
        }
        let offset = Int(bitPattern: dstBase) - Int(bitPattern: arena.baseAddress)
        return PackedArenaSlice(buffer: dst, byteOffset: offset)
    }

    /// Constrói as linhas de texto 3D diegético para os painéis `CB-01..CB-06` ativos e âncoras próximas.
    /// Regra Zero-WIMP inegociável: em `ST0` ou `ST4`, retorna estritamente `[]` (0 glifos).
    public static func buildDiegeticTextLines(
        controller: MotherDropController,
        platenSystem: MagneticPlatenSystem,
        secondBrain: SecondBrainStore,
        near origin: SIMD3<Float>,
        telemetry: DiegeticTelemetrySnapshot,
        maxRadiusMeters: Float = 25.0,
        maxAnchors: Int = 16
    ) -> [DiegeticTextLine] {
        guard controller.state != .st0Quiescent,
              controller.state != .st4ZenSilence else {
            return []
        }

        var lines: [DiegeticTextLine] = []
        let activePlatens = platenSystem.materializedPlatens

        for platen in activePlatens {
            let textLines = platenTextLines(for: platen, telemetry: telemetry, brainCount: secondBrain.count)
            lines.append(contentsOf: textLines)
        }

        let nearbyNodes = secondBrain.search(near: origin, maxRadiusMeters: maxRadiusMeters)
        for node in nearbyNodes.prefix(max(0, maxAnchors)) {
            let anchorPos = node.anchorXYZ.simd + SIMD3<Float>(0, 0.08, 0)
            let measurementSuffix: String
            if let firstMeasure = node.measurementsMM.sorted(by: { $0.key < $1.key }).first {
                measurementSuffix = " " + String(format: "%.0f MM", Double(firstMeasure.value))
            } else {
                measurementSuffix = ""
            }
            let shortLabel = String(node.label.prefix(18)).uppercased()
            lines.append(
                DiegeticTextLine(
                    text: "\(shortLabel)\(measurementSuffix)",
                    originWorld: anchorPos,
                    azimuthRadians: 0.0,
                    glyphSizeMeters: 0.020,
                    truthmodeVerified: telemetry.truthmodeVerified,
                    isBillboard: true
                )
            )
        }

        return lines
    }

    /// Empacota todas as linhas de texto 3D diegético diretamente na `MetalArenaAllocator` (Heap Zero).
    /// Garante estritamente `nil` (0 glifos / 0 bytes alocados) em `ST0` e `ST4`.
    public static func packDiegeticGlyphs(
        controller: MotherDropController,
        platenSystem: MagneticPlatenSystem,
        secondBrain: SecondBrainStore,
        near origin: SIMD3<Float>,
        telemetry: DiegeticTelemetrySnapshot,
        maxRadiusMeters: Float = 25.0,
        maxAnchors: Int = 16,
        into arena: MetalArenaAllocator
    ) throws -> PackedArenaSlice<DiegeticGlyphInstanceGPU>? {
        let lines = buildDiegeticTextLines(
            controller: controller,
            platenSystem: platenSystem,
            secondBrain: secondBrain,
            near: origin,
            telemetry: telemetry,
            maxRadiusMeters: maxRadiusMeters,
            maxAnchors: maxAnchors
        )
        guard !lines.isEmpty,
              let packed = try DiegeticTextPacker.pack(lines: lines, into: arena) else {
            return nil
        }
        return PackedArenaSlice(buffer: packed.buffer, byteOffset: packed.byteOffset)
    }

    /// Rótulo compacto de lente para exibição diegética nos painéis `CB-02` / `CB-03`.
    public static func compactLensLabel(for engine: UniversalLensEngine) -> String {
        let active = engine.activeRecipe.normalizedWeights
        if active.count > 1 {
            return "BLEND \(active.count)X"
        }
        guard let only = active.keys.first else { return "LN-04 NDT" }
        switch only {
        case .bioMedical: return "LN-01 BIO"
        case .botanySoil: return "LN-02 BOTANY"
        case .mineralogy: return "LN-03 MINERAL"
        case .ndtCAD:     return "LN-04 NDT"
        case .emThermal:  return "LN-05 THERMAL"
        case .skill:      return "SKILL LENS"
        }
    }

    public static func ordinalIndex(for id: PlatenID) -> Int {
        switch id {
        case .cb01CaptureTruthmode:  return 0
        case .cb02MetrologyBOM:      return 1
        case .cb03UniversalLens:     return 2
        case .cb04ResearchKnowledge: return 3
        case .cb05SecondBrainGraph:  return 4
        case .cb06BuildFabrication:  return 5
        }
    }

    public static func categoryCode(for category: SpatialMemoryCategory) -> Int {
        switch category {
        case .plant:     return 0
        case .animal:    return 1
        case .soil:      return 2
        case .structure: return 3
        case .object:    return 4
        case .scenario:  return 5
        }
    }

    private static func platenTextLines(
        for platen: CurvedSpatialPlaten,
        telemetry: DiegeticTelemetrySnapshot,
        brainCount: Int
    ) -> [DiegeticTextLine] {
        let base = platen.worldPosition
        let topOffset = SIMD3<Float>(0, 0.032, 0)
        let bottomOffset = SIMD3<Float>(0, -0.028, 0)

        switch platen.id {
        case .cb01CaptureTruthmode:
            let u95Text = telemetry.truthmodeVerified
                ? String(format: "U95: %.2f MM", Double(telemetry.truthmodeU95Mm))
                : String(format: "U95: %.2f MM PROB", Double(telemetry.truthmodeU95Mm))
            return [
                DiegeticTextLine(
                    text: "CB-01 LIDAR",
                    originWorld: base + topOffset,
                    azimuthRadians: platen.azimuthRadians,
                    glyphSizeMeters: 0.018,
                    truthmodeVerified: telemetry.truthmodeVerified
                ),
                DiegeticTextLine(
                    text: u95Text,
                    originWorld: base + bottomOffset,
                    azimuthRadians: platen.azimuthRadians,
                    glyphSizeMeters: 0.022,
                    truthmodeVerified: telemetry.truthmodeVerified
                )
            ]

        case .cb02MetrologyBOM:
            let bomLine = String(
                format: "VOL %.0f CM3",
                Double(telemetry.bomTotalVolumeCM3)
            )
            return [
                DiegeticTextLine(
                    text: "CB-02 \(telemetry.activeLensLabel)",
                    originWorld: base + topOffset,
                    azimuthRadians: platen.azimuthRadians,
                    glyphSizeMeters: 0.018,
                    truthmodeVerified: telemetry.truthmodeVerified
                ),
                DiegeticTextLine(
                    text: bomLine,
                    originWorld: base + bottomOffset,
                    azimuthRadians: platen.azimuthRadians,
                    glyphSizeMeters: 0.020,
                    truthmodeVerified: telemetry.truthmodeVerified
                )
            ]

        case .cb03UniversalLens:
            let j2000Tag: String = if telemetry.isCelestialCoupled {
                telemetry.hasCelestialLock ? "J2000 LOCK" : "J2000 PROB"
            } else {
                "J2000 STBY"
            }
            let scaleText = String(format: "10^%.1f M %@", Double(telemetry.scaleExponentM), j2000Tag)
            let scaleVerified = !telemetry.isCelestialCoupled || telemetry.hasCelestialLock
            return [
                DiegeticTextLine(
                    text: "CB-03 \(telemetry.activeLensLabel)",
                    originWorld: base + topOffset,
                    azimuthRadians: platen.azimuthRadians,
                    glyphSizeMeters: 0.018,
                    truthmodeVerified: scaleVerified
                ),
                DiegeticTextLine(
                    text: scaleText,
                    originWorld: base + bottomOffset,
                    azimuthRadians: platen.azimuthRadians,
                    glyphSizeMeters: 0.020,
                    truthmodeVerified: scaleVerified
                )
            ]

        case .cb04ResearchKnowledge:
            return [
                DiegeticTextLine(
                    text: "CB-04 MCP",
                    originWorld: base + topOffset,
                    azimuthRadians: platen.azimuthRadians,
                    glyphSizeMeters: 0.018,
                    truthmodeVerified: telemetry.truthmodeVerified
                ),
                DiegeticTextLine(
                    text: telemetry.truthmodeVerified ? "TRUTHMODE OK" : "OFFLINE PROB",
                    originWorld: base + bottomOffset,
                    azimuthRadians: platen.azimuthRadians,
                    glyphSizeMeters: 0.020,
                    truthmodeVerified: telemetry.truthmodeVerified
                )
            ]

        case .cb05SecondBrainGraph:
            return [
                DiegeticTextLine(
                    text: "CB-05 BRAIN",
                    originWorld: base + topOffset,
                    azimuthRadians: platen.azimuthRadians,
                    glyphSizeMeters: 0.018,
                    truthmodeVerified: true
                ),
                DiegeticTextLine(
                    text: "\(brainCount) NODES",
                    originWorld: base + bottomOffset,
                    azimuthRadians: platen.azimuthRadians,
                    glyphSizeMeters: 0.020,
                    truthmodeVerified: true
                )
            ]

        case .cb06BuildFabrication:
            let crcFlag = telemetry.gsdxCRC64Valid ? "OK" : "ERR"
            let summaryTop = "GSDX \(telemetry.gsdxSplatCount) CRC:\(crcFlag)"
            let summaryBottom = String(
                format: "V:%.0f M:%.0fG",
                Double(telemetry.bomTotalVolumeCM3),
                Double(telemetry.bomTotalMassG)
            )
            return [
                DiegeticTextLine(
                    text: summaryTop,
                    originWorld: base + topOffset,
                    azimuthRadians: platen.azimuthRadians,
                    glyphSizeMeters: 0.018,
                    truthmodeVerified: telemetry.gsdxCRC64Valid
                ),
                DiegeticTextLine(
                    text: summaryBottom,
                    originWorld: base + bottomOffset,
                    azimuthRadians: platen.azimuthRadians,
                    glyphSizeMeters: 0.020,
                    truthmodeVerified: telemetry.gsdxCRC64Valid
                )
            ]
        }
    }
}
