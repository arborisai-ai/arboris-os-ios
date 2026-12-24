import Foundation
import GSDXOmni
import MetalEngine

/// Estados canônicos da Máquina de Estados Cinética da Gota-Mãe (ST0–ST8).
public enum MotherDropState: UInt8, CaseIterable, Sendable, Equatable {
    case st0Quiescent = 0
    case st1FovealMeniscus = 1
    case st2RadialMenu = 2
    case st3MetrologyCompass = 3
    case st4ZenSilence = 4
    case st5SecondBrain = 5
    case st6ActiveCapsule = 6
    case st7UltraScan = 7
    case st8PowersOfTen = 8
}

/// Eventos cinéticos que dirigem a FSM ST0–ST8 sem nenhum controle 2D WIMP.
public enum MotherDropEvent: Sendable, Equatable {
    case hoverOrTouchProximity
    case singleTap
    case doubleTap
    case holdZen
    case openSecondBrain
    case activateCapsule(SpatialIntent)
    case startUltraScan
    case enterPowersOfTen(scaleExponentM: Float)
    case returnToRest
}

/// Erro explícito para transições inválidas na FSM cinética ST0–ST8.
public enum MotherDropTransitionError: Error, Equatable, Sendable {
    case invalidTransition(from: MotherDropState, event: MotherDropEvent)
    case scaleExponentOutOfRange(Float)
}

/// Preferência ergonômica de empunhadura para ancoragem da Gota-Mãe na base da viewport 3D.
public enum ThumbHandedness: Sendable, Equatable {
    case center
    case leftThumb
    case rightThumb
}

/// Ancoragem ergonômica da Gota-Mãe na zona inferior da viewport 3D ao alcance natural do polegar.
public struct ThumbZoneAnchor: Sendable, Equatable {
    /// Coordenada normalizada horizontal [0, 1] (0 = esquerda, 0.5 = centro, 1 = direita).
    public let normalizedU: Float
    /// Coordenada normalizada vertical [0, 1] a partir da base (0 = borda inferior, 1 = topo).
    public let normalizedV: Float
    /// Coordenadas NDC equivalentes [-1, 1] para o shader `MotherDropSDF.metal`.
    public let ndcPosition: SIMD2<Float>
    /// Posição na viewport 3D em metros (respeitando distância ergonômica VAC ~1.45 m).
    public let viewportPositionMeters: SIMD3<Float>

    public init(
        normalizedU: Float,
        normalizedV: Float,
        viewportDepthMeters: Float = 1.45
    ) {
        self.normalizedU = normalizedU
        self.normalizedV = normalizedV
        let ndcX = normalizedU * 2.0 - 1.0
        let ndcY = normalizedV * 2.0 - 1.0
        self.ndcPosition = SIMD2<Float>(ndcX, ndcY)
        self.viewportPositionMeters = SIMD3<Float>(
            ndcX * 0.42,
            ndcY * 0.44,
            viewportDepthMeters
        )
    }

    /// Ancoragem ergonômica canônica na base da viewport 3D ao alcance do polegar.
    public static func ergonomic(for handedness: ThumbHandedness = .center) -> ThumbZoneAnchor {
        switch handedness {
        case .center:
            return ThumbZoneAnchor(normalizedU: 0.50, normalizedV: 0.11)
        case .leftThumb:
            return ThumbZoneAnchor(normalizedU: 0.34, normalizedV: 0.13)
        case .rightThumb:
            return ThumbZoneAnchor(normalizedU: 0.66, normalizedV: 0.13)
        }
    }

    /// Garante que a Gota-Mãe permanece na zona inferior ergonômica ao alcance do polegar:
    /// horizontalmente em [0.25, 0.75] e verticalmente no terço inferior [0.05, 0.25] (NDC Y em [-0.90, -0.50]).
    public var isWithinErgonomicThumbReach: Bool {
        let uOk = normalizedU >= 0.25 && normalizedU <= 0.75
        let vOk = normalizedV >= 0.05 && normalizedV <= 0.25
        let ndcYOk = ndcPosition.y >= -0.90 && ndcPosition.y <= -0.50
        return uOk && vOk && ndcYOk
    }
}

/// Projeção geométrica do Dock Líquido magnético acoplado à Gota-Mãe Heptacamada (C1–C7).
public struct LiquidDockProjection: Sendable, Equatable {
    public let expansion: Float
    public let smoothMinK: Float
    public let activeLayersC1ToC7: Int
    public let visibleCapsuleCount: Int
    public let capsuleOffsetsNDC: [SIMD2<Float>]

    public static let collapsed = LiquidDockProjection(
        expansion: 0.0,
        smoothMinK: 0.02,
        activeLayersC1ToC7: 2,
        visibleCapsuleCount: 0,
        capsuleOffsetsNDC: []
    )
}

/// Controlador puro (0% HUD 2D / 100% Zero-WIMP) da Gota-Mãe Heptacamada (C1–C7) e do Dock Líquido.
public struct MotherDropController: Sendable, Equatable {
    public static let minPowersOfTenExponent: Float = -9.0
    public static let maxPowersOfTenExponent: Float = 11.0

    public private(set) var state: MotherDropState
    public private(set) var activeIntent: SpatialIntent
    public private(set) var scaleExponentM: Float
    public private(set) var thumbAnchor: ThumbZoneAnchor
    public private(set) var truthmodeU95Mm: Float

    public init(
        handedness: ThumbHandedness = .center,
        truthmodeU95Mm: Float = 0.5
    ) {
        self.state = .st0Quiescent
        self.activeIntent = .none
        self.scaleExponentM = 0.0
        self.thumbAnchor = .ergonomic(for: handedness)
        self.truthmodeU95Mm = truthmodeU95Mm
    }

    /// Projeção atual do Dock Líquido magnético derivada deterministicamente do estado ST0–ST8.
    public var liquidDockProjection: LiquidDockProjection {
        switch state {
        case .st0Quiescent:
            return .collapsed
        case .st4ZenSilence:
            return LiquidDockProjection(
                expansion: 0.0,
                smoothMinK: 0.01,
                activeLayersC1ToC7: 1,
                visibleCapsuleCount: 0,
                capsuleOffsetsNDC: []
            )
        case .st1FovealMeniscus:
            return LiquidDockProjection(
                expansion: 0.25,
                smoothMinK: 0.045,
                activeLayersC1ToC7: 4,
                visibleCapsuleCount: 0,
                capsuleOffsetsNDC: []
            )
        case .st2RadialMenu:
            return LiquidDockProjection(
                expansion: 0.90,
                smoothMinK: 0.075,
                activeLayersC1ToC7: 7,
                visibleCapsuleCount: 6,
                capsuleOffsetsNDC: Self.arcOffsets(count: 6, radius: 0.22)
            )
        case .st3MetrologyCompass:
            return LiquidDockProjection(
                expansion: 0.70,
                smoothMinK: 0.06,
                activeLayersC1ToC7: 7,
                visibleCapsuleCount: 3,
                capsuleOffsetsNDC: Self.arcOffsets(count: 3, radius: 0.19)
            )
        case .st5SecondBrain:
            return LiquidDockProjection(
                expansion: 0.75,
                smoothMinK: 0.065,
                activeLayersC1ToC7: 7,
                visibleCapsuleCount: 2,
                capsuleOffsetsNDC: Self.arcOffsets(count: 2, radius: 0.18)
            )
        case .st6ActiveCapsule:
            return LiquidDockProjection(
                expansion: 0.85,
                smoothMinK: 0.07,
                activeLayersC1ToC7: 7,
                visibleCapsuleCount: 3,
                capsuleOffsetsNDC: Self.arcOffsets(count: 3, radius: 0.20)
            )
        case .st7UltraScan:
            return LiquidDockProjection(
                expansion: 0.65,
                smoothMinK: 0.055,
                activeLayersC1ToC7: 7,
                visibleCapsuleCount: 2,
                capsuleOffsetsNDC: Self.arcOffsets(count: 2, radius: 0.17)
            )
        case .st8PowersOfTen:
            return LiquidDockProjection(
                expansion: 0.80,
                smoothMinK: 0.06,
                activeLayersC1ToC7: 7,
                visibleCapsuleCount: 1,
                capsuleOffsetsNDC: [SIMD2<Float>(0.0, 0.18)]
            )
        }
    }

    /// Executa transição validada da FSM ST0–ST8 atualizando intenção espacial e projeção líquida.
    @discardableResult
    public mutating func handle(_ event: MotherDropEvent) throws -> MotherDropState {
        switch (state, event) {
        case (_, .returnToRest):
            resetToRest()
            return state

        case (_, .holdZen):
            state = .st4ZenSilence
            activeIntent = .none
            return state

        // A partir de ST0 (Quiescente)
        case (.st0Quiescent, .hoverOrTouchProximity):
            state = .st1FovealMeniscus
            return state
        case (.st0Quiescent, .singleTap):
            state = .st2RadialMenu
            return state
        case (.st0Quiescent, .doubleTap):
            state = .st3MetrologyCompass
            activeIntent = .metrology
            return state

        // A partir de ST1 (Foveal / Menisco)
        case (.st1FovealMeniscus, .hoverOrTouchProximity):
            return state
        case (.st1FovealMeniscus, .singleTap):
            state = .st2RadialMenu
            return state
        case (.st1FovealMeniscus, .doubleTap):
            state = .st3MetrologyCompass
            activeIntent = .metrology
            return state
        case (.st1FovealMeniscus, .openSecondBrain):
            state = .st5SecondBrain
            activeIntent = .secondBrain
            return state
        case (.st1FovealMeniscus, .activateCapsule(let intent)):
            guard intent != .none else {
                throw MotherDropTransitionError.invalidTransition(from: state, event: event)
            }
            state = .st6ActiveCapsule
            activeIntent = intent
            return state
        case (.st1FovealMeniscus, .startUltraScan):
            state = .st7UltraScan
            activeIntent = .capture
            return state
        case (.st1FovealMeniscus, .enterPowersOfTen(let exponent)):
            try applyPowersOfTen(exponent)
            return state

        // A partir de ST2 (Menu Radial 1-Clique)
        case (.st2RadialMenu, .singleTap):
            resetToRest()
            return state
        case (.st2RadialMenu, .doubleTap):
            state = .st3MetrologyCompass
            activeIntent = .metrology
            return state
        case (.st2RadialMenu, .openSecondBrain):
            state = .st5SecondBrain
            activeIntent = .secondBrain
            return state
        case (.st2RadialMenu, .activateCapsule(let intent)):
            guard intent != .none else {
                throw MotherDropTransitionError.invalidTransition(from: state, event: event)
            }
            state = .st6ActiveCapsule
            activeIntent = intent
            return state
        case (.st2RadialMenu, .startUltraScan):
            state = .st7UltraScan
            activeIntent = .capture
            return state
        case (.st2RadialMenu, .enterPowersOfTen(let exponent)):
            try applyPowersOfTen(exponent)
            return state

        // A partir de ST3 (Metrologia / Bússola 2-Cliques)
        case (.st3MetrologyCompass, .singleTap):
            state = .st2RadialMenu
            return state
        case (.st3MetrologyCompass, .startUltraScan):
            state = .st7UltraScan
            activeIntent = .capture
            return state
        case (.st3MetrologyCompass, .enterPowersOfTen(let exponent)):
            try applyPowersOfTen(exponent)
            return state
        case (.st3MetrologyCompass, .activateCapsule(let intent)):
            guard intent != .none else {
                throw MotherDropTransitionError.invalidTransition(from: state, event: event)
            }
            state = .st6ActiveCapsule
            activeIntent = intent
            return state

        // A partir de ST4 (Silêncio Zen) — requer despertar explícito para ST1 ou ST0
        case (.st4ZenSilence, .hoverOrTouchProximity), (.st4ZenSilence, .singleTap):
            state = .st1FovealMeniscus
            activeIntent = .none
            return state

        // A partir de ST5 (Second Brain)
        case (.st5SecondBrain, .singleTap):
            state = .st2RadialMenu
            return state
        case (.st5SecondBrain, .activateCapsule(let intent)):
            guard intent != .none else {
                throw MotherDropTransitionError.invalidTransition(from: state, event: event)
            }
            state = .st6ActiveCapsule
            activeIntent = intent
            return state

        // A partir de ST6 (Cápsula Ativa)
        case (.st6ActiveCapsule, .singleTap):
            state = .st2RadialMenu
            return state
        case (.st6ActiveCapsule, .activateCapsule(let intent)):
            guard intent != .none else {
                throw MotherDropTransitionError.invalidTransition(from: state, event: event)
            }
            activeIntent = intent
            return state
        case (.st6ActiveCapsule, .openSecondBrain):
            state = .st5SecondBrain
            activeIntent = .secondBrain
            return state
        case (.st6ActiveCapsule, .startUltraScan):
            state = .st7UltraScan
            activeIntent = .capture
            return state
        case (.st6ActiveCapsule, .enterPowersOfTen(let exponent)):
            try applyPowersOfTen(exponent)
            return state

        // A partir de ST7 (Ultra-Scan LiDAR Truthmode)
        case (.st7UltraScan, .singleTap):
            state = .st2RadialMenu
            return state
        case (.st7UltraScan, .doubleTap):
            state = .st3MetrologyCompass
            activeIntent = .metrology
            return state

        // A partir de ST8 (Powers of Ten)
        case (.st8PowersOfTen, .singleTap):
            state = .st2RadialMenu
            return state
        case (.st8PowersOfTen, .enterPowersOfTen(let exponent)):
            try applyPowersOfTen(exponent)
            return state

        default:
            throw MotherDropTransitionError.invalidTransition(from: state, event: event)
        }
    }

    /// Atualiza telemetria Truthmode (U95 mm) exibida na camada C6 da Gota-Mãe.
    public mutating func updateTruthmodeTelemetry(u95Mm: Float) {
        truthmodeU95Mm = max(0, u95Mm)
    }

    /// Retorno seguro e determinístico ao repouso ST0 (0 painéis, Dock recolhido).
    public mutating func resetToRest() {
        state = .st0Quiescent
        activeIntent = .none
        scaleExponentM = 0.0
    }

    private mutating func applyPowersOfTen(_ exponent: Float) throws {
        guard exponent.isFinite,
              exponent >= Self.minPowersOfTenExponent,
              exponent <= Self.maxPowersOfTenExponent else {
            throw MotherDropTransitionError.scaleExponentOutOfRange(exponent)
        }
        scaleExponentM = exponent
        state = .st8PowersOfTen
        activeIntent = .powersOfTen
    }

    private static func arcOffsets(count: Int, radius: Float) -> [SIMD2<Float>] {
        guard count > 0 else { return [] }
        if count == 1 {
            return [SIMD2<Float>(0, radius)]
        }
        let startAngle: Float = .pi * 0.16
        let endAngle: Float = .pi * 0.84
        let step = (endAngle - startAngle) / Float(count - 1)
        return (0..<count).map { idx in
            let angle = startAngle + step * Float(idx)
            return SIMD2<Float>(cos(angle) * radius, sin(angle) * radius)
        }
    }
}
