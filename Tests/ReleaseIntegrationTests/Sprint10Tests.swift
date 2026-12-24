import Foundation
import Testing
import GSDXOmni
import GSDXOmniC
import MetalEngine
import SpatialUI
import IntentAndResearch
import Monetization

private actor Sprint10MockHTTPTransport: HTTPTransport {
    private let payload: Data
    private let statusCode: Int

    init(payload: Data, statusCode: Int = 200) {
        self.payload = payload
        self.statusCode = statusCode
    }

    func fetch(url: URL, timeoutSeconds: TimeInterval) async throws -> (Data, Int) {
        _ = url
        _ = timeoutSeconds
        return (payload, statusCode)
    }
}

@Suite("Sprint 10 — Interactive 3D SpatialRaycaster for CB-01..06 & SecondBrain Anchors Suite")
struct Sprint10Tests {

    @Test("SpatialRaycaster: unproject, acerto exato em CB-06, acerto em âncora 3D, desempate z-order e miss limpo")
    func raycastPlatenAnchorZOrderAndMiss() throws {
        // 1. Valida unproject determinístico no centro da viewport (0.5, 0.5)
        let flipZ = SpatialMatrix4x4(
            c0: SIMD4<Float>(1, 0,  0, 0),
            c1: SIMD4<Float>(0, 1,  0, 0),
            c2: SIMD4<Float>(0, 0, -1, 0),
            c3: SIMD4<Float>(0, 0,  0, 1)
        )
        let centerRay = SpatialRaycaster.unproject(
            normalizedPoint: SIMD2<Float>(0.5, 0.5),
            inverseViewProjection: flipZ
        )
        #expect(abs(centerRay.origin.x) < 1e-5)
        #expect(abs(centerRay.origin.y) < 1e-5)
        #expect(abs(centerRay.direction.z + 1.0) < 1e-5)

        // 2. Materializa CB-06 (.construction -> CB-02, CB-06)
        var controller = MotherDropController()
        var platens = MagneticPlatenSystem()
        _ = try controller.handle(.singleTap) // ST2
        _ = try controller.handle(.activateCapsule(.construction)) // ST6 (.construction)
        platens.sync(with: controller, deltaTime: 0.1)

        guard let cb06 = platens.platens[.cb06BuildFabrication], cb06.isMaterialized else {
            Issue.record("CB-06 deveria estar materializado sob intenção .construction")
            return
        }

        // Raio apontando exatamente para o centro do painel CB-06
        let rayToCB06 = Ray3D(origin: .zero, direction: cb06.worldPosition)
        let cb06Hit = SpatialRaycaster.pick(
            ray: rayToCB06,
            motherDropState: controller.state,
            activePlatens: platens.materializedPlatens,
            anchors: []
        )
        if case .platen(let id, let dist) = cb06Hit {
            #expect(id == .cb06BuildFabrication)
            #expect(dist > 0.0)
        } else {
            Issue.record("Esperava acerto em .platen(.cb06BuildFabrication), obtido: \(cb06Hit)")
        }

        // 3. Acerto em âncora 3D isolada do SecondBrainStore
        let anchorID = UUID()
        let anchorPos = SIMD3<Float>(0.0, 0.65, -2.0)
        let anchorTarget = SpatialAnchorTarget(id: anchorID, worldPosition: anchorPos, radiusMeters: 0.15)
        let rayToAnchor = Ray3D(origin: .zero, direction: anchorPos)
        let anchorHit = SpatialRaycaster.pick(
            ray: rayToAnchor,
            motherDropState: controller.state,
            activePlatens: platens.materializedPlatens,
            anchors: [anchorTarget]
        )
        if case .brainAnchor(let hitID, let dist) = anchorHit {
            #expect(hitID == anchorID)
            #expect(dist > 1.5 && dist < 2.2)
        } else {
            Issue.record("Esperava acerto em .brainAnchor, obtido: \(anchorHit)")
        }

        // 4. Desempate por menor distância (z-order): âncora na frente do CB-06 vence; atrás perde
        let closerAnchorID = UUID()
        let closerAnchor = SpatialAnchorTarget(
            id: closerAnchorID,
            worldPosition: cb06.worldPosition * 0.55,
            radiusMeters: 0.14
        )
        let zFrontHit = SpatialRaycaster.pick(
            ray: rayToCB06,
            motherDropState: controller.state,
            activePlatens: platens.materializedPlatens,
            anchors: [closerAnchor]
        )
        if case .brainAnchor(let hitID, _) = zFrontHit {
            #expect(hitID == closerAnchorID)
        } else {
            Issue.record("Âncora mais próxima deveria vencer o desempate z-order, obtido: \(zFrontHit)")
        }

        let fartherAnchor = SpatialAnchorTarget(
            id: UUID(),
            worldPosition: cb06.worldPosition * 2.2,
            radiusMeters: 0.14
        )
        let zBackHit = SpatialRaycaster.pick(
            ray: rayToCB06,
            motherDropState: controller.state,
            activePlatens: platens.materializedPlatens,
            anchors: [fartherAnchor]
        )
        if case .platen(let id, _) = zBackHit {
            #expect(id == .cb06BuildFabrication)
        } else {
            Issue.record("Painel CB-06 mais próximo deveria vencer âncora atrás dele, obtido: \(zBackHit)")
        }

        // 5. Miss limpo apontando na direção oposta (+Z)
        let missRay = Ray3D(origin: .zero, direction: SIMD3<Float>(0, 0, 1))
        let missHit = SpatialRaycaster.pick(
            ray: missRay,
            motherDropState: controller.state,
            activePlatens: platens.materializedPlatens,
            anchors: [closerAnchor, anchorTarget]
        )
        #expect(missHit == .none)
    }

    @Test("Regra Zero-WIMP: em ST0 e ST4 o SpatialRaycaster retorna estritamente .none")
    func raycastStrictlyReturnsNoneInST0AndST4() {
        let forcedPlaten = CurvedSpatialPlaten(
            id: .cb06BuildFabrication,
            isMaterialized: true,
            azimuthRadians: 0.0,
            elevationRadians: 0.0,
            worldPosition: SIMD3<Float>(0, 0, -1.45),
            magneticAttractionStrength: 1.0
        )
        let anchor = SpatialAnchorTarget(
            id: UUID(),
            worldPosition: SIMD3<Float>(0, 0, -0.8),
            radiusMeters: 0.25
        )
        let directRay = Ray3D(origin: .zero, direction: SIMD3<Float>(0, 0, -1))

        let hitST0 = SpatialRaycaster.pick(
            ray: directRay,
            motherDropState: .st0Quiescent,
            activePlatens: [forcedPlaten],
            anchors: [anchor]
        )
        #expect(hitST0 == .none)

        let hitST4 = SpatialRaycaster.pick(
            ray: directRay,
            motherDropState: .st4ZenSilence,
            activePlatens: [forcedPlaten],
            anchors: [anchor]
        )
        #expect(hitST4 == .none)
    }

    @Test("Integração de ação: hit em âncora -> LiveMCPResearchClient; hit em CB-06 -> StoreKitGate + GSDXBOMExporter")
    func raycastActionIntegrationMCPAndBOMExport() async throws {
        // 1. Hit em âncora 3D do SecondBrainStore -> pesquisa profunda LiveMCPResearchClient (via MockHTTPTransport)
        let store = try SecondBrainStore()
        let node = SpatialMemoryNode(
            gsdxFilePath: "/local/araucaria_field.gsdx",
            anchorXYZ: SIMD3<Float>(0.0, 0.0, -1.6),
            label: "Araucaria angustifolia",
            category: .plant
        )
        try store.upsert(node)

        let emptyLocalForExternalCheck = try SecondBrainStore()
        let inatJSON = """
        {"total_results":1,"results":[{"id":53618,"name":"Araucaria angustifolia","rank":"species","preferred_common_name":"Paraná Pine"}]}
        """
        let mcpClient = LiveMCPResearchClient(
            secondBrain: emptyLocalForExternalCheck,
            transport: Sprint10MockHTTPTransport(payload: Data(inatJSON.utf8), statusCode: 200),
            isOnline: true
        )

        let rayToNode = Ray3D(origin: .zero, direction: node.anchorXYZ.simd)
        let anchorHit = SpatialRaycaster.pick(
            ray: rayToNode,
            motherDropState: .st6ActiveCapsule,
            activePlatens: [],
            anchors: [SpatialAnchorTarget(id: node.id, worldPosition: node.anchorXYZ.simd)]
        )
        if case .brainAnchor(let hitNodeID, _) = anchorHit,
           let matchedNode = store.node(id: hitNodeID) {
            let result = try await mcpClient.execute(
                query: ResearchQuery(
                    text: matchedNode.label,
                    category: matchedNode.category,
                    preferredConnectors: [.iNaturalist]
                )
            )
            #expect(result.status == .verifiedExternal)
            #expect(result.truthmodeVerified == true)
            #expect(result.citations.first?.contains("iNaturalist:53618") == true)
        } else {
            Issue.record("Esperava hit na âncora do SecondBrainStore")
        }

        // 2. Hit em CB-06 -> StoreKitGate (uses2DPaywall == false) + GSDXBOMExporter + destaque na arena
        let tmpGSDX = FileManager.default.temporaryDirectory
            .appendingPathComponent("cb06_raycast_\(UUID().uuidString).gsdx")
        defer { try? FileManager.default.removeItem(at: tmpGSDX) }

        var splat = GsdxSplat24B()
        splat.pos_xyz = (0.0, 0.0, 1.5)
        var item = GsdxParametricItem64B()
        item.primitive_id = 7
        item.material_code = 105
        item.dimensions_mm = (2000, 1000, 150)
        item.volume_cm3 = 300_000.0
        item.estimated_mass_g = 180_000.0
        try GSDXOmniWriter().write(to: tmpGSDX, splats: [splat], parametricItems: [item])

        var controller = MotherDropController()
        var platens = MagneticPlatenSystem()
        _ = try controller.handle(.singleTap)
        _ = try controller.handle(.activateCapsule(.construction))
        platens.sync(with: controller, deltaTime: 0.1)

        let cb06Pos = platens.platens[.cb06BuildFabrication]!.worldPosition
        let cb06Hit = SpatialRaycaster.pick(
            ray: Ray3D(origin: .zero, direction: cb06Pos),
            motherDropState: controller.state,
            activePlatens: platens.materializedPlatens,
            anchors: []
        )
        guard case .platen(.cb06BuildFabrication, _) = cb06Hit else {
            Issue.record("Esperava hit em CB-06")
            return
        }

        let gate = StoreKitGate(initialTier: .free)
        #expect(gate.uses2DPaywall == false)
        if case .requiresDiegeticUpgrade(let directive) = gate.evaluateAccess(to: .parametricBOM) {
            #expect(directive.uses2DPaywall == false)
            #expect(directive.targetPlaten == .cb06BuildFabrication)
        } else {
            Issue.record("Free tier deveria emitir diretiva 3D diegética sem paywall 2D")
        }

        gate.setTier(.pro)
        #expect(gate.evaluateAccess(to: .parametricBOM) == .granted(tier: .pro))

        let doc = try GSDXOmniReader().read(from: tmpGSDX)
        let csv = GSDXBOMExporter().exportBOMCSV(from: doc)
        #expect(csv.contains("total_volume_cm3=300000.000"))
        #expect(csv.contains("total_estimated_mass_g=180000.000"))

        // Confirma destaque bioluminescente Heap Zero para o painel selecionado na arena
        let arena = try MetalArenaAllocator(capacityBytes: 4096)
        let packedSelected = try SpatialScenePacker.packActivePlatens(
            from: platens,
            selectedPlatenID: .cb06BuildFabrication,
            into: arena
        )
        #expect(packedSelected?.count == 2)
        if let buf = packedSelected?.buffer {
            let cb06Inst = buf.first { Int($0.anglesAndAttraction.w) == SpatialScenePacker.ordinalIndex(for: .cb06BuildFabrication) }
            #expect(cb06Inst?.borderColorAlpha.w == 1.0)
            #expect(cb06Inst?.anglesAndAttraction.z == 1.0)
        }
    }
}
