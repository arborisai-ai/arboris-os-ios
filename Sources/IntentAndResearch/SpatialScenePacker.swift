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

/// Empacotador Heap Zero (`0.00 B/frame`) para projeção 3D dos painéis `CB-01..CB-06`
/// e âncoras próximas do `SecondBrainStore` na `MetalArenaAllocator`.
public enum SpatialScenePacker: Sendable {
    /// Empacota exclusivamente os painéis materializados (`0` instâncias em `ST0`/`ST4`)
    /// diretamente na `MetalArenaAllocator` alinhada em 64 B (múltiplo de 16 B).
    public static func packActivePlatens(
        from system: MagneticPlatenSystem,
        into arena: MetalArenaAllocator
    ) throws -> PackedArenaSlice<PlatenRenderInstanceGPU>? {
        let active = system.materializedPlatens
        guard !active.isEmpty else {
            return nil
        }

        let dst = try arena.allocate(count: active.count, as: PlatenRenderInstanceGPU.self)
        for (idx, platen) in active.enumerated() {
            let platenOrdinal = Self.ordinalIndex(for: platen.id)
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
                    platen.magneticAttractionStrength,
                    Float(platenOrdinal)
                ),
                borderColorAlpha: PlatenRenderInstanceGPU.borderColor(forPlatenIndex: platenOrdinal)
            )
        }

        let offset = Int(bitPattern: dst.baseAddress!) - Int(bitPattern: arena.baseAddress)
        return PackedArenaSlice(buffer: dst, byteOffset: offset)
    }

    /// Empacota as âncoras 3D próximas do `SecondBrainStore` diretamente na `MetalArenaAllocator`.
    public static func packNearbyAnchors(
        from store: SecondBrainStore,
        near origin: SIMD3<Float>,
        maxRadiusMeters: Float = 25.0,
        maxCount: Int = 128,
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
            dst[idx] = BrainAnchorGPU(
                worldPosAndConfidence: SIMD4<Float>(
                    node.anchorXYZ.x,
                    node.anchorXYZ.y,
                    node.anchorXYZ.z,
                    1.0
                ),
                categoryColorAndCode: BrainAnchorGPU.colorAndCode(forCategoryCode: catCode)
            )
        }

        let offset = Int(bitPattern: dst.baseAddress!) - Int(bitPattern: arena.baseAddress)
        return PackedArenaSlice(buffer: dst, byteOffset: offset)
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
}
