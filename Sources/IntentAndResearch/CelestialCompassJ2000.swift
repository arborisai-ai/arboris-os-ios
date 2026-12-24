import Foundation
import GSDXOmni
import GSDXOmniC

/// Erros explícitos de entrada da Bússola Celestial J2000.
public enum CelestialCompassError: Error, Equatable, Sendable {
    case invalidCoordinate
    case invalidAngles
    case invalidCalibration(Float)
}

/// Coordenada geográfica do observador (WGS-84) compatível com `GsdxHeaderV10Omni.geo_lat_lon_alt`.
public struct GeographicCoordinate: Sendable, Equatable {
    public let latitudeDeg: Double
    public let longitudeDeg: Double
    public let altitudeMeters: Double

    public init(latitudeDeg: Double, longitudeDeg: Double, altitudeMeters: Double = 0.0) throws {
        guard latitudeDeg.isFinite, longitudeDeg.isFinite, altitudeMeters.isFinite,
              latitudeDeg >= -90.0, latitudeDeg <= 90.0,
              longitudeDeg >= -180.0, longitudeDeg <= 180.0 else {
            throw CelestialCompassError.invalidCoordinate
        }
        self.latitudeDeg = latitudeDeg
        self.longitudeDeg = longitudeDeg
        self.altitudeMeters = altitudeMeters
    }
}

/// Leitura sensorial (azimute, elevação, posição geográfica, timestamp e qualidade de calibração).
public struct CelestialSensorReading: Sendable, Equatable {
    public let azimuthDeg: Double
    public let elevationDeg: Double
    public let observerLocation: GeographicCoordinate
    public let unixTimestampSeconds: Double
    public let headingAccuracyDeg: Double
    public let calibrationConfidence: Float

    public init(
        azimuthDeg: Double,
        elevationDeg: Double,
        observerLocation: GeographicCoordinate,
        unixTimestampSeconds: Double,
        headingAccuracyDeg: Double = 1.0,
        calibrationConfidence: Float = 0.98
    ) {
        self.azimuthDeg = azimuthDeg
        self.elevationDeg = elevationDeg
        self.observerLocation = observerLocation
        self.unixTimestampSeconds = unixTimestampSeconds
        self.headingAccuracyDeg = headingAccuracyDeg
        self.calibrationConfidence = calibrationConfidence
    }
}

/// Orientação celestial resolvida no referencial equatorial J2000.
public struct CelestialOrientationJ2000: Sendable, Equatable {
    /// Quatérnio unitário WXYZ gravável diretamente em `GsdxHeaderV10Omni.j2000_quat_wxyz`.
    public let j2000QuatWXYZ: SIMD4<Float>
    /// Vetor unitário horizontal ENU (East, North, Up) derivado de azimute/elevação.
    public let horizontalUnitVector: SIMD3<Double>
    /// Vetor unitário equatorial J2000 `(cos(dec)*cos(ra), cos(dec)*sin(ra), sin(dec))`.
    public let celestialUnitVector: SIMD3<Double>
    /// Ascensão reta aproximada em graus `[0, 360)`.
    public let rightAscensionDeg: Double
    /// Declinação aproximada em graus `[-90, +90]`.
    public let declinationDeg: Double
    /// Tempo Sideral Local (LST) aproximado em graus `[0, 360)`.
    public let localSiderealTimeDeg: Double
    /// Flag Truthmode: `true` somente quando calibração >= 0.95 e erro de rumo <= 2.5°.
    public let hasCelestialLock: Bool

    /// Obrigatório em Truthmode: sem lock celestial válido, ativa envelope probabilístico.
    public var probabilisticEnvelope: Bool {
        !hasCelestialLock
    }
}

/// Bússola Celestial no referencial J2000 (Clean-Room, zero dependências externas).
public struct CelestialCompassJ2000: Sendable, Equatable {
    public static let lockConfidenceThreshold: Float = 0.95
    public static let maxHeadingAccuracyForLockDeg: Double = 2.5

    public init() {}

    /// Converte azimute (0°=Norte, 90°=Leste) e elevação (-90°..+90°) para vetor unitário ENU.
    public func horizontalUnitVector(azimuthDeg: Double, elevationDeg: Double) -> SIMD3<Double> {
        let az = azimuthDeg * .pi / 180.0
        let el = elevationDeg * .pi / 180.0
        let cosEl = cos(el)
        return SIMD3<Double>(
            cosEl * sin(az), // East
            cosEl * cos(az), // North
            sin(el)          // Up
        )
    }

    /// Resolve a orientação celestial equatorial J2000 (RA, Dec, vetor unitário, `j2000_quat_wxyz` e `hasCelestialLock`).
    public func resolve(reading: CelestialSensorReading) throws -> CelestialOrientationJ2000 {
        guard reading.azimuthDeg.isFinite,
              reading.elevationDeg.isFinite,
              reading.elevationDeg >= -90.0,
              reading.elevationDeg <= 90.0,
              reading.unixTimestampSeconds.isFinite else {
            throw CelestialCompassError.invalidAngles
        }
        guard reading.calibrationConfidence.isFinite,
              reading.calibrationConfidence >= 0.0,
              reading.calibrationConfidence <= 1.0 else {
            throw CelestialCompassError.invalidCalibration(reading.calibrationConfidence)
        }

        let azNorm = Self.normalizeDegrees360(reading.azimuthDeg)
        let azRad = azNorm * .pi / 180.0
        let elRad = reading.elevationDeg * .pi / 180.0
        let latRad = reading.observerLocation.latitudeDeg * .pi / 180.0

        // Dia Juliano e dias desde a época J2000.0 (2000-01-01T12:00:00 TT ~ JD 2451545.0)
        let julianDate = 2_440_587.5 + (reading.unixTimestampSeconds / 86_400.0)
        let daysSinceJ2000 = julianDate - 2_451_545.0

        // GMST linear padrão (USNO/IAU) -> Tempo Sideral Local (LST)
        let gmstDeg = Self.normalizeDegrees360(280.460_618_37 + 360.985_647_366_29 * daysSinceJ2000)
        let lstDeg = Self.normalizeDegrees360(gmstDeg + reading.observerLocation.longitudeDeg)

        // Transformação Horizontal (Az, El, Lat) -> Equatorial (Dec, Ângulo Horário H -> RA)
        let sinDec = max(-1.0, min(1.0, sin(elRad) * sin(latRad) + cos(elRad) * cos(latRad) * cos(azRad)))
        let decRad = asin(sinDec)
        let sinH = -sin(azRad) * cos(elRad)
        let cosH = sin(elRad) * cos(latRad) - cos(elRad) * sin(latRad) * cos(azRad)
        let hourAngleDeg = atan2(sinH, cosH) * 180.0 / .pi
        let raDeg = Self.normalizeDegrees360(lstDeg - hourAngleDeg)
        let raRad = raDeg * .pi / 180.0
        let decDeg = decRad * 180.0 / .pi

        let horizVec = horizontalUnitVector(azimuthDeg: azNorm, elevationDeg: reading.elevationDeg)
        let cosDec = cos(decRad)
        let eqVec = SIMD3<Double>(
            cosDec * cos(raRad),
            cosDec * sin(raRad),
            sin(decRad)
        )

        let quat = Self.quaternionFromForwardToTarget(
            from: SIMD3<Double>(0, 0, 1),
            to: eqVec
        )

        let hasLock = reading.calibrationConfidence >= Self.lockConfidenceThreshold
            && reading.headingAccuracyDeg.isFinite
            && reading.headingAccuracyDeg >= 0.0
            && reading.headingAccuracyDeg <= Self.maxHeadingAccuracyForLockDeg

        return CelestialOrientationJ2000(
            j2000QuatWXYZ: quat,
            horizontalUnitVector: horizVec,
            celestialUnitVector: eqVec,
            rightAscensionDeg: raDeg,
            declinationDeg: decDeg,
            localSiderealTimeDeg: lstDeg,
            hasCelestialLock: hasLock
        )
    }

    /// Grava `j2000_quat_wxyz` e `geo_lat_lon_alt` no header `.GSDX v10-OMNI`.
    public func applyToHeader(
        _ header: inout GsdxHeaderV10Omni,
        orientation: CelestialOrientationJ2000,
        location: GeographicCoordinate
    ) {
        let q = orientation.j2000QuatWXYZ
        header.j2000_quat_wxyz = (q.x, q.y, q.z, q.w)
        header.geo_lat_lon_alt = (
            location.latitudeDeg,
            location.longitudeDeg,
            location.altitudeMeters
        )
    }

    private static func normalizeDegrees360(_ degrees: Double) -> Double {
        let m = degrees.truncatingRemainder(dividingBy: 360.0)
        return m < 0 ? m + 360.0 : m
    }

    /// Calcula quatérnio unitário WXYZ que gira `from` até `to`.
    private static func quaternionFromForwardToTarget(
        from: SIMD3<Double>,
        to: SIMD3<Double>
    ) -> SIMD4<Float> {
        let d = from.x * to.x + from.y * to.y + from.z * to.z
        if d > 0.999_999 {
            return SIMD4<Float>(1, 0, 0, 0)
        }
        if d < -0.999_999 {
            // Rotação de 180° em torno do eixo X
            return SIMD4<Float>(0, 1, 0, 0)
        }
        let cx = from.y * to.z - from.z * to.y
        let cy = from.z * to.x - from.x * to.z
        let cz = from.x * to.y - from.y * to.x
        let w = 1.0 + d
        let invNorm = 1.0 / (w * w + cx * cx + cy * cy + cz * cz).squareRoot()
        return SIMD4<Float>(
            Float(w * invNorm),
            Float(cx * invNorm),
            Float(cy * invNorm),
            Float(cz * invNorm)
        )
    }
}
