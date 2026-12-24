import Foundation
#if canImport(simd)
import simd
#endif

/// Matriz 4×4 em colunas (`SIMD4<Float>`) 100% portável (Linux Swift 6 + Apple `simd_float4x4`),
/// usada para `unproject` determinístico sem dependências de UIKit/SwiftUI.
public struct SpatialMatrix4x4: Sendable, Equatable {
    public var c0: SIMD4<Float>
    public var c1: SIMD4<Float>
    public var c2: SIMD4<Float>
    public var c3: SIMD4<Float>

    public static let identity = SpatialMatrix4x4(
        c0: SIMD4<Float>(1, 0, 0, 0),
        c1: SIMD4<Float>(0, 1, 0, 0),
        c2: SIMD4<Float>(0, 0, 1, 0),
        c3: SIMD4<Float>(0, 0, 0, 1)
    )

    public init(c0: SIMD4<Float>, c1: SIMD4<Float>, c2: SIMD4<Float>, c3: SIMD4<Float>) {
        self.c0 = c0
        self.c1 = c1
        self.c2 = c2
        self.c3 = c3
    }

    #if canImport(simd)
    public init(_ m: simd_float4x4) {
        self.c0 = m.columns.0
        self.c1 = m.columns.1
        self.c2 = m.columns.2
        self.c3 = m.columns.3
    }
    #endif

    /// Multiplica a matriz por um vetor coluna `SIMD4<Float>`.
    public func multiply(_ v: SIMD4<Float>) -> SIMD4<Float> {
        c0 * v.x + c1 * v.y + c2 * v.z + c3 * v.w
    }
}

/// Raio 3D no espaço do mundo com direção unitária garantida.
public struct Ray3D: Sendable, Equatable {
    public let origin: SIMD3<Float>
    public let direction: SIMD3<Float>

    public init(origin: SIMD3<Float>, direction: SIMD3<Float>) {
        self.origin = origin
        let len = (direction.x * direction.x
            + direction.y * direction.y
            + direction.z * direction.z).squareRoot()
        if len > 1e-6 {
            self.direction = direction / len
        } else {
            self.direction = SIMD3<Float>(0, 0, -1)
        }
    }

    /// Retorna o ponto sobre o raio à distância `distance` metros da origem.
    public func point(at distance: Float) -> SIMD3<Float> {
        origin + direction * distance
    }
}

/// Descritor desacoplado de uma âncora 3D visível do `SecondBrainStore` para interseção por esfera.
public struct SpatialAnchorTarget: Sendable, Equatable {
    public let id: UUID
    public let worldPosition: SIMD3<Float>
    public let radiusMeters: Float

    public init(id: UUID, worldPosition: SIMD3<Float>, radiusMeters: Float = 0.14) {
        self.id = id
        self.worldPosition = worldPosition
        self.radiusMeters = max(0.01, radiusMeters)
    }
}

/// Resultado determinístico de Raycast 3D sobre painéis `CB-01..CB-06` e âncoras do `SecondBrainStore`.
public enum SpatialHitResult: Equatable, Sendable {
    case platen(PlatenID, distance: Float)
    case brainAnchor(UUID, distance: Float)
    case none
}

/// Motor analítico de Raycast 3D 100% Zero-WIMP (0% UIKit/SwiftUI/CoreText).
/// Em `ST0` e `ST4`, retorna estritamente `.none` para manter a tela 100% limpa.
public enum SpatialRaycaster: Sendable {
    /// Meias dimensões canônicas dos painéis curvos `CB-01..CB-06` (alinhadas a `MagneticPlatensAndAnchors.metal`).
    public static let defaultPlatenHalfExtents = SIMD2<Float>(0.24, 0.15)
    private static let minHitDistance: Float = 1e-4

    /// Converte toque normalizado `(u, v)` em `[0, 1]` (origem inferior-esquerda) para `Ray3D` no espaço do mundo.
    public static func unproject(
        normalizedPoint: SIMD2<Float>,
        inverseViewProjection: SpatialMatrix4x4
    ) -> Ray3D {
        let ndcX = normalizedPoint.x * 2.0 - 1.0
        let ndcY = normalizedPoint.y * 2.0 - 1.0

        // Convenção Metal NDC: z = 0.0 (near plane), z = 1.0 (far plane)
        let nearClip = SIMD4<Float>(ndcX, ndcY, 0.0, 1.0)
        let farClip = SIMD4<Float>(ndcX, ndcY, 1.0, 1.0)

        let nearH = inverseViewProjection.multiply(nearClip)
        let farH = inverseViewProjection.multiply(farClip)

        let nearW = abs(nearH.w) > 1e-6 ? nearH.w : 1.0
        let farW = abs(farH.w) > 1e-6 ? farH.w : 1.0

        let nearWorld = SIMD3<Float>(nearH.x / nearW, nearH.y / nearW, nearH.z / nearW)
        let farWorld = SIMD3<Float>(farH.x / farW, farH.y / farW, farH.z / farW)

        return Ray3D(origin: nearWorld, direction: farWorld - nearWorld)
    }

    #if canImport(simd)
    /// Sobrecarga nativa Apple aceitando `simd_float4x4` diretamente da câmera ARKit/Metal.
    public static func unproject(
        normalizedPoint: SIMD2<Float>,
        inverseViewProjection: simd_float4x4
    ) -> Ray3D {
        unproject(
            normalizedPoint: normalizedPoint,
            inverseViewProjection: SpatialMatrix4x4(inverseViewProjection)
        )
    }
    #endif

    /// Interseção analítica raio vs. plano/retângulo orientado de um painel `CurvedSpatialPlaten`.
    public static func intersectPlaten(
        ray: Ray3D,
        platen: CurvedSpatialPlaten,
        halfExtents: SIMD2<Float> = defaultPlatenHalfExtents
    ) -> Float? {
        guard platen.isMaterialized else { return nil }

        let cosAz = cos(platen.azimuthRadians)
        let sinAz = sin(platen.azimuthRadians)
        let rightAxis = SIMD3<Float>(cosAz, 0.0, sinAz)
        let upAxis = SIMD3<Float>(0.0, 1.0, 0.0)
        let normalAxis = SIMD3<Float>(-sinAz, 0.0, cosAz)

        let denom = dot(ray.direction, normalAxis)
        guard abs(denom) > 1e-6 else { return nil }

        let t = dot(platen.worldPosition - ray.origin, normalAxis) / denom
        guard t > minHitDistance, t.isFinite else { return nil }

        let hitPoint = ray.point(at: t)
        let delta = hitPoint - platen.worldPosition
        let localX = dot(delta, rightAxis)
        let localY = dot(delta, upAxis)

        guard abs(localX) <= halfExtents.x && abs(localY) <= halfExtents.y else {
            return nil
        }
        return t
    }

    /// Interseção analítica raio vs. esfera envolvente de uma âncora 3D do `SecondBrainStore`.
    public static func intersectAnchor(
        ray: Ray3D,
        anchor: SpatialAnchorTarget
    ) -> Float? {
        let oc = ray.origin - anchor.worldPosition
        let b = dot(oc, ray.direction)
        let c = dot(oc, oc) - anchor.radiusMeters * anchor.radiusMeters
        let discriminant = b * b - c
        guard discriminant >= 0.0 else { return nil }

        let sqrtD = discriminant.squareRoot()
        let tNear = -b - sqrtD
        if tNear > minHitDistance {
            return tNear
        }
        let tFar = -b + sqrtD
        if tFar > minHitDistance {
            return tFar
        }
        return nil
    }

    /// Seleciona o alvo 3D válido mais próximo (`menor distance > 0`).
    /// Regra Zero-WIMP estrita: em `ST0` ou `ST4`, retorna imediatamente `.none`.
    public static func pick(
        ray: Ray3D,
        motherDropState: MotherDropState,
        activePlatens: [CurvedSpatialPlaten],
        anchors: [SpatialAnchorTarget],
        platenHalfExtents: SIMD2<Float> = defaultPlatenHalfExtents
    ) -> SpatialHitResult {
        guard motherDropState != .st0Quiescent,
              motherDropState != .st4ZenSilence else {
            return .none
        }

        var bestResult: SpatialHitResult = .none
        var bestDistance: Float = .greatestFiniteMagnitude

        for platen in activePlatens where platen.isMaterialized {
            if let dist = intersectPlaten(ray: ray, platen: platen, halfExtents: platenHalfExtents),
               dist < bestDistance {
                bestDistance = dist
                bestResult = .platen(platen.id, distance: dist)
            }
        }

        for anchor in anchors {
            if let dist = intersectAnchor(ray: ray, anchor: anchor),
               dist < bestDistance {
                bestDistance = dist
                bestResult = .brainAnchor(anchor.id, distance: dist)
            }
        }

        return bestResult
    }

    private static func dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        a.x * b.x + a.y * b.y + a.z * b.z
    }
}
