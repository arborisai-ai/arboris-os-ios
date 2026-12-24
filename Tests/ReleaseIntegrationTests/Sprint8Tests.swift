import Foundation
import Testing
import MetalEngine
import SpatialUI
import IntentAndResearch

@Suite("Sprint 8 — On-Device Vision Classifier, 5 Shaders & 3D Platens/Anchors Packing Suite")
struct Sprint8Tests {

    @Test("RuleBasedVisualMapper: mapeamento de planta, animal, solo, estrutura e objeto + lente recomendada")
    func ruleBasedVisualMapperCategoriesAndLenses() {
        let mapper = RuleBasedVisualMapper()

        let plant = mapper.classify(rawIdentifier: "conifer_tree_foliage", confidence: 0.91)
        #expect(plant.mappedCategory == .plant)
        #expect(plant.recommendedLens == .botanySoil)
        #expect(plant.truthmodeVerified == true)

        let animal = mapper.classify(rawIdentifier: "domestic_dog_canine", confidence: 0.88)
        #expect(animal.mappedCategory == .animal)
        #expect(animal.recommendedLens == .botanySoil)
        #expect(animal.truthmodeVerified == true)

        let soil = mapper.classify(rawIdentifier: "quartz_mineral_rock", confidence: 0.85)
        #expect(soil.mappedCategory == .soil)
        #expect(soil.recommendedLens == .mineralogy)
        #expect(soil.truthmodeVerified == true)

        let structure = mapper.classify(rawIdentifier: "steel_bridge_beam", confidence: 0.93)
        #expect(structure.mappedCategory == .structure)
        #expect(structure.recommendedLens == .ndtCAD)
        #expect(structure.truthmodeVerified == true)

        let object = mapper.classify(rawIdentifier: "ceramic_coffee_mug", confidence: 0.79)
        #expect(object.mappedCategory == .object)
        #expect(object.recommendedLens == .ndtCAD)
        #expect(object.truthmodeVerified == true)
    }

    @Test("Enforcement #TRUTHMODE: confiança < 0.70 -> truthmodeVerified == false; >= 0.70 -> true")
    func truthmodeVisionConfidenceCutoff() {
        let mapper = RuleBasedVisualMapper()

        let low = mapper.classify(rawIdentifier: "pine_leaf", confidence: 0.699)
        #expect(low.truthmodeVerified == false)
        #expect(mapper.canAutoPersistDefinitiveLabel(for: low) == false)

        let zero = mapper.classify(rawIdentifier: "granite_soil", confidence: 0.0)
        #expect(zero.truthmodeVerified == false)
        #expect(mapper.canAutoPersistDefinitiveLabel(for: zero) == false)

        let exactThreshold = mapper.classify(rawIdentifier: "pine_leaf", confidence: 0.70)
        #expect(exactThreshold.truthmodeVerified == true)
        #expect(mapper.canAutoPersistDefinitiveLabel(for: exactThreshold) == true)

        let high = mapper.classify(rawIdentifier: "engine_turbine", confidence: 0.96)
        #expect(high.truthmodeVerified == true)
        #expect(mapper.canAutoPersistDefinitiveLabel(for: high) == true)
    }

    @Test("MetalShaderCatalog: presença dos 5 shaders .metal e alinhamento 16 B das structs GPU")
    func fiveBundledMetalShadersAnd16ByteGPUStructs() throws {
        let expected = [
            "Splat2D3D4D",
            "MotherDropSDF",
            "UniversalLensMRT",
            "PowersOfTenZoom",
            "MagneticPlatensAndAnchors"
        ]
        for name in expected {
            #expect(MetalShaderCatalog.requiredShaderNames.contains(name))
        }

        for name in expected {
            #expect(MetalShaderCatalog.shaderURL(named: name) != nil, "Shader \(name).metal ausente")
            let src = try MetalShaderCatalog.shaderSource(named: name)
            #expect(!src.isEmpty)
        }

        let platenShader = try MetalShaderCatalog.shaderSource(
            named: MetalShaderCatalog.magneticPlatensAndAnchorsName
        )
        #expect(platenShader.contains("static_assert(sizeof(PlatenRenderInstanceGPU) == 48"))
        #expect(platenShader.contains("static_assert(sizeof(BrainAnchorGPU) == 32"))
        #expect(platenShader.contains("magnetic_platen_vertex"))
        #expect(platenShader.contains("magnetic_platen_fragment"))
        #expect(platenShader.contains("brain_anchor_vertex"))
        #expect(platenShader.contains("brain_anchor_fragment"))

        // Verifica paridade binária exata entre Swift e MSL (múltiplos de 16 B)
        #expect(MemoryLayout<PlatenRenderInstanceGPU>.stride == 48)
        #expect(MemoryLayout<PlatenRenderInstanceGPU>.alignment == 16)
        #expect(MemoryLayout<BrainAnchorGPU>.stride == 32)
        #expect(MemoryLayout<BrainAnchorGPU>.alignment == 16)
    }

    @Test("Integração MagneticPlatenSystem + SecondBrainStore na Arena Heap Zero (0 painéis em ST0)")
    func heapZeroPackingPlatensAndSecondBrainAnchors() throws {
        let arena = try MetalArenaAllocator(capacityBytes: 8192)
        var controller = MotherDropController()
        var platens = MagneticPlatenSystem()

        let store = try SecondBrainStore()
        try store.upsert(SpatialMemoryNode(
            gsdxFilePath: "/local/plant.gsdx",
            anchorXYZ: SIMD3<Float>(0.5, 0.2, 1.8),
            label: "Araucária Próxima",
            category: .plant
        ))
        try store.upsert(SpatialMemoryNode(
            gsdxFilePath: "/local/structure.gsdx",
            anchorXYZ: SIMD3<Float>(-1.2, 0.5, 2.4),
            label: "Viga Estrutural Próxima",
            category: .structure
        ))
        try store.upsert(SpatialMemoryNode(
            gsdxFilePath: "/local/far_soil.gsdx",
            anchorXYZ: SIMD3<Float>(90.0, 0.0, 90.0),
            label: "Amostra de Solo Distante",
            category: .soil
        ))

        // 1. Em repouso ST0: 0 painéis empacotados na arena (Zero-WIMP estrito)
        platens.sync(with: controller)
        let st0Platens = try SpatialScenePacker.packActivePlatens(from: platens, into: arena)
        #expect(st0Platens == nil)
        #expect(arena.usedBytes == 0)

        // 2. Sob intenção ativa (.research -> CB-03, CB-04, CB-05) + âncoras próximas do SecondBrainStore
        _ = try controller.handle(.singleTap) // ST2
        _ = try controller.handle(.activateCapsule(.research)) // ST6 (.research)
        platens.sync(with: controller)

        let activePlatens = try SpatialScenePacker.packActivePlatens(from: platens, into: arena)
        #expect(activePlatens?.count == 3)
        #expect((activePlatens?.byteOffset ?? -1) % 64 == 0)

        let nearbyAnchors = try SpatialScenePacker.packNearbyAnchors(
            from: store,
            near: SIMD3<Float>(0, 0, 1.5),
            maxRadiusMeters: 10.0,
            into: arena
        )
        #expect(nearbyAnchors?.count == 2)
        #expect((nearbyAnchors?.byteOffset ?? -1) % 64 == 0)

        // Cores distintas por categoria (planta != estrutura)
        if let buf = nearbyAnchors?.buffer, buf.count == 2 {
            let c0 = buf[0].categoryColorAndCode
            let c1 = buf[1].categoryColorAndCode
            #expect(c0 != c1)
        }

        // Reset O(1) Heap Zero libera a arena para o próximo frame sem realocar baseAddress
        let baseBefore = Int(bitPattern: arena.baseAddress)
        arena.resetFrame()
        #expect(arena.usedBytes == 0)
        #expect(Int(bitPattern: arena.baseAddress) == baseBefore)
    }
}
