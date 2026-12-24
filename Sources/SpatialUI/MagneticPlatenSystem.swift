import Foundation

/// Identificadores canônicos dos 6 painéis espaciais curvos (CB-01 a CB-06).
public enum PlatenID: String, CaseIterable, Sendable, Equatable, Hashable {
    case cb01CaptureTruthmode = "CB-01"
    case cb02MetrologyBOM = "CB-02"
    case cb03UniversalLens = "CB-03"
    case cb04ResearchKnowledge = "CB-04"
    case cb05SecondBrainGraph = "CB-05"
    case cb06BuildFabrication = "CB-06"
}

/// Intenções espaciais ativas que governam a materialização seletiva de CB-01..CB-06.
public enum SpatialIntent: Sendable, Equatable {
    case none
    case capture
    case research
    case construction
    case metrology
    case secondBrain
    case powersOfTen

    /// Conjunto exato de painéis espaciais que devem se materializar para cada intenção.
    public var requiredPlatens: Set<PlatenID> {
        switch self {
        case .none:
            return []
        case .capture:
            return [.cb01CaptureTruthmode, .cb02MetrologyBOM]
        case .research:
            return [.cb03UniversalLens, .cb04ResearchKnowledge, .cb05SecondBrainGraph]
        case .construction:
            return [.cb02MetrologyBOM, .cb06BuildFabrication]
        case .metrology:
            return [.cb01CaptureTruthmode, .cb02MetrologyBOM, .cb03UniversalLens]
        case .secondBrain:
            return [.cb04ResearchKnowledge, .cb05SecondBrainGraph]
        case .powersOfTen:
            return [.cb03UniversalLens]
        }
    }
}

/// Estado espacial 3D de um painel curvo (100% no Viewport 3D — zero overlays UIKit/SwiftUI 2D).
public struct CurvedSpatialPlaten: Sendable, Equatable {
    public let id: PlatenID
    public let isMaterialized: Bool
    public let curvatureRadiusMeters: Float
    public let azimuthRadians: Float
    public let elevationRadians: Float
    public let distanceMeters: Float
    public let worldPosition: SIMD3<Float>
    public let magneticAttractionStrength: Float
    /// Invariante arquitetural Zero-WIMP: sempre `false` (nenhum elemento 2D sobreposto).
    public let uses2DOverlay: Bool

    public init(
        id: PlatenID,
        isMaterialized: Bool,
        curvatureRadiusMeters: Float = 1.45,
        azimuthRadians: Float,
        elevationRadians: Float,
        distanceMeters: Float = 1.45,
        worldPosition: SIMD3<Float>,
        magneticAttractionStrength: Float
    ) {
        self.id = id
        self.isMaterialized = isMaterialized
        self.curvatureRadiusMeters = curvatureRadiusMeters
        self.azimuthRadians = azimuthRadians
        self.elevationRadians = elevationRadians
        self.distanceMeters = distanceMeters
        self.worldPosition = worldPosition
        self.magneticAttractionStrength = magneticAttractionStrength
        self.uses2DOverlay = false
    }
}

/// Orquestrador dos 6 painéis espaciais curvos **CB-01 a CB-06** com atração magnética à viewport 3D.
/// Garante estritamente 0 painéis materializados em repouso (`ST0` ou `ST4`).
public struct MagneticPlatenSystem: Sendable, Equatable {
    public static let canonicalCurvatureRadiusMeters: Float = 1.45
    public static let magneticSpringStiffness: Float = 14.0

    public private(set) var platens: [PlatenID: CurvedSpatialPlaten]

    public init() {
        var initial: [PlatenID: CurvedSpatialPlaten] = [:]
        for id in PlatenID.allCases {
            let slot = Self.canonicalSlotAngles(for: id)
            initial[id] = CurvedSpatialPlaten(
                id: id,
                isMaterialized: false,
                curvatureRadiusMeters: Self.canonicalCurvatureRadiusMeters,
                azimuthRadians: slot.azimuth,
                elevationRadians: slot.elevation,
                distanceMeters: Self.canonicalCurvatureRadiusMeters,
                worldPosition: SIMD3<Float>(0, 0, -Self.canonicalCurvatureRadiusMeters),
                magneticAttractionStrength: 0.0
            )
        }
        self.platens = initial
    }

    /// Lista determinística dos painéis atualmente materializados na cena 3D.
    public var materializedPlatens: [CurvedSpatialPlaten] {
        PlatenID.allCases.compactMap { id in
            guard let platen = platens[id], platen.isMaterialized else { return nil }
            return platen
        }
    }

    /// Conjunto de IDs atualmente materializados na cena 3D.
    public var materializedIDs: Set<PlatenID> {
        Set(materializedPlatens.map(\.id))
    }

    /// Sincroniza a materialização e a atração magnética dos painéis CB-01..CB-06
    /// com o estado da Gota-Mãe e a direção da viewport 3D (sem nenhum HUD 2D).
    public mutating func sync(
        with controller: MotherDropController,
        overrideIntent: SpatialIntent? = nil,
        viewportOrigin: SIMD3<Float> = SIMD3<Float>(0, 0, 0),
        viewportForward: SIMD3<Float> = SIMD3<Float>(0, 0, -1),
        deltaTime: Float = 1.0 / 120.0
    ) {
        // Regra Zero-WIMP inegociável: em repouso ST0 ou Silêncio Zen ST4, 0 painéis visíveis.
        let effectiveIntent: SpatialIntent
        switch controller.state {
        case .st0Quiescent, .st4ZenSilence:
            effectiveIntent = .none
        default:
            effectiveIntent = overrideIntent ?? controller.activeIntent
        }

        let targetIDs = effectiveIntent.requiredPlatens
        let forward = Self.normalized(viewportForward, fallback: SIMD3<Float>(0, 0, -1))
        let worldUp = SIMD3<Float>(0, 1, 0)
        let right = Self.normalized(Self.cross(forward, worldUp), fallback: SIMD3<Float>(1, 0, 0))
        let up = Self.normalized(Self.cross(right, forward), fallback: worldUp)

        // Fator de atração magnética amortecido (spring-damped) rumo à viewport 3D
        let dt = max(0.001, min(deltaTime, 0.1))
        let pullFactor = 1.0 - exp(-Self.magneticSpringStiffness * dt)

        for id in PlatenID.allCases {
            let shouldMaterialize = targetIDs.contains(id)
            let slot = Self.canonicalSlotAngles(for: id)
            let radius = Self.canonicalCurvatureRadiusMeters

            let cosEl = cos(slot.elevation)
            let dir = Self.normalized(
                forward * (cos(slot.azimuth) * cosEl)
                    + right * (sin(slot.azimuth) * cosEl)
                    + up * sin(slot.elevation),
                fallback: forward
            )
            let targetPos = viewportOrigin + dir * radius

            let previous = platens[id]
            let prevPos = previous?.worldPosition ?? targetPos
            let attractedPos = shouldMaterialize
                ? (prevPos + (targetPos - prevPos) * pullFactor)
                : targetPos
            let strength: Float = shouldMaterialize
                ? min(1.0, max(0.25, (previous?.magneticAttractionStrength ?? 0.0) + pullFactor))
                : 0.0

            platens[id] = CurvedSpatialPlaten(
                id: id,
                isMaterialized: shouldMaterialize,
                curvatureRadiusMeters: radius,
                azimuthRadians: slot.azimuth,
                elevationRadians: slot.elevation,
                distanceMeters: radius,
                worldPosition: attractedPos,
                magneticAttractionStrength: strength
            )
        }
    }

    private static func canonicalSlotAngles(for id: PlatenID) -> (azimuth: Float, elevation: Float) {
        switch id {
        case .cb01CaptureTruthmode:  return (-0.42,  0.08)
        case .cb02MetrologyBOM:      return ( 0.42,  0.08)
        case .cb03UniversalLens:     return ( 0.00,  0.16)
        case .cb04ResearchKnowledge: return (-0.52, -0.06)
        case .cb05SecondBrainGraph:  return ( 0.52, -0.06)
        case .cb06BuildFabrication:  return ( 0.00, -0.10)
        }
    }

    private static func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(
            a.y * b.z - a.z * b.y,
            a.z * b.x - a.x * b.z,
            a.x * b.y - a.y * b.x
        )
    }

    private static func normalized(_ v: SIMD3<Float>, fallback: SIMD3<Float>) -> SIMD3<Float> {
        let len = (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot()
        guard len > 1e-6 else { return fallback }
        return v / len
    }
}
