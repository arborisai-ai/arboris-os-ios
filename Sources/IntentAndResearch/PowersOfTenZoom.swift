import Foundation
import GSDXOmni
import GSDXOmniC

/// Regimes visuais contínuos do Zoom Infinito *Powers of Ten* (10^-9 m a 10^+11 m).
public enum ScaleRegime: UInt32, CaseIterable, Sendable, Equatable {
    /// 10^-9 m .. 10^-6 m (atômico / molecular)
    case atomic = 0
    /// 10^-6 m .. 10^-2 m (microscópico / celular / microestrutura)
    case microscopic = 1
    /// 10^-2 m .. 10^+1 m (escala de objeto AR / humano)
    case objectAR = 2
    /// 10^+1 m .. 10^+5 m (arquitetural / urbano / topográfico)
    case architectural = 3
    /// 10^+5 m .. 10^+8 m (planetário / orbital baixo)
    case planetary = 4
    /// 10^+8 m .. 10^+11 m (celestial / sistema solar)
    case celestial = 5
}

/// Erros explícitos do controlador de escala *Powers of Ten*.
public enum PowersOfTenError: Error, Equatable, Sendable {
    case nonFiniteExponent
    case invalidConfidence(Float)
}

/// Estado instantâneo do Zoom Infinito integrado à Lente Universal e à Bússola J2000.
public struct PowersOfTenState: Sendable, Equatable {
    /// Expoente de escala em metros (`-9.0 ... +11.0`), gravável em `GsdxHeaderV10Omni.scale_exponent_m`.
    public let scaleExponentM: Float
    /// Indica se o valor solicitado foi limitado com segurança ao intervalo `[-9.0, +11.0]`.
    public let wasClamped: Bool
    /// Regime visual mapeado automaticamente para a década atual.
    public let regime: ScaleRegime
    /// Escala física correspondente em metros (`10^scaleExponentM`).
    public let metersPerUnit: Double
    /// Fator suave `[0.0, 1.0]` de cross-fade semântico próximo às fronteiras de regime.
    public let semanticFadeProgress: Float
    /// `true` quando o expoente entra no regime planetário/celestial (`>= 5.0`).
    public let isCelestialCompassCoupled: Bool
    /// Orientação J2000 acoplada automaticamente quando `isCelestialCompassCoupled == true` e há leitura sensorial.
    public let celestialOrientation: CelestialOrientationJ2000?
    /// Confiança sensorial efetiva `[0.0, 1.0]`.
    public let confidence: Float
    /// Truthmode: `true` se confiança < 0.95 ou se acoplado ao regime celestial sem lock J2000.
    public let probabilisticEnvelope: Bool
}

/// Controlador do **Zoom Infinito Powers of Ten** (`10^-9 m` a `10^+11 m`) acoplado à
/// Lente Universal e à `CelestialCompassJ2000`.
public struct PowersOfTenZoom: Sendable, Equatable {
    public static let minExponentM: Float = -9.0
    public static let maxExponentM: Float = 11.0
    public static let celestialCouplingThresholdM: Float = 5.0
    public static let deterministicConfidenceThreshold: Float = 0.95

    public let compass: CelestialCompassJ2000
    public private(set) var currentState: PowersOfTenState

    public init(
        initialExponentM: Float = 0.0,
        compass: CelestialCompassJ2000 = CelestialCompassJ2000()
    ) {
        self.compass = compass
        let clamped = min(Self.maxExponentM, max(Self.minExponentM, initialExponentM))
        let regime = Self.regime(for: clamped)
        let coupled = clamped >= Self.celestialCouplingThresholdM
        self.currentState = PowersOfTenState(
            scaleExponentM: clamped,
            wasClamped: clamped != initialExponentM,
            regime: regime,
            metersPerUnit: pow(10.0, Double(clamped)),
            semanticFadeProgress: Self.semanticFade(for: clamped, in: regime),
            isCelestialCompassCoupled: coupled,
            celestialOrientation: nil,
            confidence: 0.99,
            probabilisticEnvelope: coupled // Sem leitura celestial acoplada -> Truthmode probabilístico
        )
    }

    /// Mapeia o expoente em metros (`-9.0 ... +11.0`) para o regime visual correspondente.
    public static func regime(for exponentM: Float) -> ScaleRegime {
        switch exponentM {
        case ..<(-6.0):
            return .atomic
        case -6.0 ..< -2.0:
            return .microscopic
        case -2.0 ..< 1.0:
            return .objectAR
        case 1.0 ..< 5.0:
            return .architectural
        case 5.0 ..< 8.0:
            return .planetary
        default:
            return .celestial
        }
    }

    /// Define a escala contínua com clamp seguro de limites e acoplamento automático da Bússola J2000 (`>= 5.0`).
    @discardableResult
    public mutating func setScale(
        exponentM: Float,
        confidence: Float = 0.99,
        celestialReading: CelestialSensorReading? = nil
    ) throws -> PowersOfTenState {
        guard exponentM.isFinite else {
            throw PowersOfTenError.nonFiniteExponent
        }
        guard confidence.isFinite, confidence >= 0.0, confidence <= 1.0 else {
            throw PowersOfTenError.invalidConfidence(confidence)
        }

        let clamped = min(Self.maxExponentM, max(Self.minExponentM, exponentM))
        let wasClamped = clamped != exponentM
        let regime = Self.regime(for: clamped)
        let isCoupled = clamped >= Self.celestialCouplingThresholdM

        let resolvedCelestial: CelestialOrientationJ2000?
        if isCoupled, let reading = celestialReading {
            resolvedCelestial = try compass.resolve(reading: reading)
        } else {
            resolvedCelestial = nil
        }

        let lacksCelestialLock = isCoupled && (resolvedCelestial?.hasCelestialLock != true)
        let probabilistic = (confidence < Self.deterministicConfidenceThreshold) || lacksCelestialLock

        let next = PowersOfTenState(
            scaleExponentM: clamped,
            wasClamped: wasClamped,
            regime: regime,
            metersPerUnit: pow(10.0, Double(clamped)),
            semanticFadeProgress: Self.semanticFade(for: clamped, in: regime),
            isCelestialCompassCoupled: isCoupled,
            celestialOrientation: resolvedCelestial,
            confidence: confidence,
            probabilisticEnvelope: probabilistic
        )
        currentState = next
        return next
    }

    /// Aplica variação contínua em décadas (`deltaDecades`) a partir da escala atual.
    @discardableResult
    public mutating func zoom(
        byDeltaDecades delta: Float,
        confidence: Float = 0.99,
        celestialReading: CelestialSensorReading? = nil
    ) throws -> PowersOfTenState {
        guard delta.isFinite else {
            throw PowersOfTenError.nonFiniteExponent
        }
        return try setScale(
            exponentM: currentState.scaleExponentM + delta,
            confidence: confidence,
            celestialReading: celestialReading
        )
    }

    /// Sincroniza `scale_exponent_m` (e `j2000_quat_wxyz` se acoplado) no header `.GSDX v10-OMNI`.
    public func applyToHeader(_ header: inout GsdxHeaderV10Omni) {
        header.scale_exponent_m = currentState.scaleExponentM
        if let celestial = currentState.celestialOrientation {
            let q = celestial.j2000QuatWXYZ
            header.j2000_quat_wxyz = (q.x, q.y, q.z, q.w)
        }
    }

    private static func semanticFade(for exponentM: Float, in regime: ScaleRegime) -> Float {
        let bounds: (Float, Float) = switch regime {
        case .atomic:        (-9.0, -6.0)
        case .microscopic:   (-6.0, -2.0)
        case .objectAR:      (-2.0,  1.0)
        case .architectural: ( 1.0,  5.0)
        case .planetary:     ( 5.0,  8.0)
        case .celestial:     ( 8.0, 11.0)
        }
        let span = max(bounds.1 - bounds.0, 1e-4)
        return min(1.0, max(0.0, (exponentM - bounds.0) / span))
    }
}
