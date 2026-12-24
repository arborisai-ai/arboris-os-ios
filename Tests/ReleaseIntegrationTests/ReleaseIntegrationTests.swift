import Foundation
import Testing
import GSDXOmni
import GSDXOmniC
import MetalEngine
import SpatialUI
import IntentAndResearch
import Monetization

@Suite("Arboris AI OS v1.0.0-omni-edge — Release Integration Suite")
struct ReleaseIntegrationTests {

    @Test("Fluxo fim-a-fim completo: LiDAR -> .GSDX BOM/mmap/CRC64 -> Intent/Lens/J2000 -> SecondBrain -> MCP -> CloudSync -> StoreKit 3D")
    func fullEndToEndEdgeFirstReleaseFlow() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arboris_release_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let gsdxURL = tmpDir.appendingPathComponent("araucaria_beam_site.gsdx")
        let brainIndexURL = tmpDir.appendingPathComponent("second_brain_index.json")

        // 1) Fusão LiDAR Truthmode + Arena Heap Zero -> gravação .GSDX v10-OMNI com BOM -> leitura mmap + CRC-64/XZ
        let arena = try MetalArenaAllocator(capacityBytes: 8192)
        let fusion = LiDARFusionPipeline()
        let intrinsics = try CameraIntrinsics(fx: 1250.0, fy: 1250.0, cx: 640.0, cy: 360.0)
        let pose = VIOPose(
            positionMeters: SIMD3<Float>(1.0, 1.5, 0.2),
            rotationQuatWXYZ: SIMD4<Float>(1.0, 0.0, 0.0, 0.0),
            poseSigmaMm: 0.35
        )
        let samples: [DepthSample] = [
            DepthSample(pixelX: 640, pixelY: 360, depthMeters: 1.8, confidence: 0.99, r: 90, g: 165, b: 80, a: 255),
            DepthSample(pixelX: 700, pixelY: 380, depthMeters: 1.9, confidence: 0.97, r: 110, g: 175, b: 95, a: 255),
            DepthSample(pixelX: 620, pixelY: 340, depthMeters: 2.3, confidence: 0.84, r: 150, g: 130, b: 100, a: 255)
        ]

        let arenaOut = try fusion.fuseIntoArena(samples: samples, intrinsics: intrinsics, pose: pose, arena: arena)
        #expect(arenaOut.buffer.count == 3)
        #expect(arenaOut.probabilisticCount == 1)
        arena.resetFrame()
        #expect(arena.usedBytes == 0)

        let batch = try fusion.fuse(samples: samples, intrinsics: intrinsics, pose: pose)
        var bomItem = GsdxParametricItem64B()
        bomItem.primitive_id = 42
        bomItem.primitive_type = 1
        bomItem.material_code = 204
        bomItem.dimensions_mm = (3200.0, 480.0, 180.0)
        bomItem.volume_cm3 = 276_480.0
        bomItem.estimated_mass_g = 171_417.6
        bomItem.tolerance_mm = 0.5

        try fusion.exportToGSDX(batch: batch, to: gsdxURL, parametricItems: [bomItem])
        let doc = try GSDXOmniReader().read(from: gsdxURL)
        #expect(doc.splats.count == 3)
        #expect(doc.parametricItems.count == 1)
        #expect(doc.totalVolumeCm3 == 276_480.0)
        #expect(doc.header.crc64_xz != 0)
        #expect(abs(doc.header.truthmode_u95_mm - batch.aggregateU95Mm) < 1e-4)

        // 2) Roteamento multimodal + Lente Universal (blend + recipeHash) + PowersOfTenZoom acoplado à Bússola J2000
        var motherDrop = MotherDropController(handedness: .center, truthmodeU95Mm: doc.header.truthmode_u95_mm)
        var platens = MagneticPlatenSystem()
        #expect(motherDrop.thumbAnchor.isWithinErgonomicThumbReach == true)

        _ = try motherDrop.handle(.singleTap) // ST2
        _ = try motherDrop.handle(.activateCapsule(.research)) // ST6 (.research)

        let router = IntentRouter()
        let resolved = router.route(
            vision: VisionSignal(distanceMeters: 1.8, focusedObjectLabel: "folha e solo de araucária", confidence: 0.97),
            voice: VoiceSignal(transcript: "identificar planta e analisar solo", confidence: 0.96),
            thumb: ThumbSignal(controller: motherDrop),
            quickPrompt: QuickPromptSignal(text: "cruzar dados botânicos e térmicos", confidence: 0.98)
        )
        #expect(resolved.kind == .identify)
        #expect(resolved.spatialIntent == .research)
        platens.sync(with: motherDrop, overrideIntent: resolved.spatialIntent)
        #expect(platens.materializedIDs == [.cb03UniversalLens, .cb04ResearchKnowledge, .cb05SecondBrainGraph])
        #expect(platens.materializedPlatens.allSatisfy { !$0.uses2DOverlay })

        var lensEngine = UniversalLensEngine()
        let recipe = try lensEngine.blend(weights: [.botanySoil: 0.65, .emThermal: 0.35])
        #expect(abs(recipe.weightSum - 1.0) < 1e-6)
        let lensHash = lensEngine.recipeHash()
        #expect(lensHash != 0)

        var zoom = PowersOfTenZoom()
        let observer = try GeographicCoordinate(latitudeDeg: -25.4284, longitudeDeg: -49.2733, altitudeMeters: 935.0)
        let reading = CelestialSensorReading(
            azimuthDeg: 120.0,
            elevationDeg: 42.0,
            observerLocation: observer,
            unixTimestampSeconds: 1_798_138_800.0,
            headingAccuracyDeg: 1.1,
            calibrationConfidence: 0.98
        )
        let planetaryState = try zoom.setScale(exponentM: 6.5, confidence: 0.98, celestialReading: reading)
        #expect(planetaryState.regime == .planetary)
        #expect(planetaryState.isCelestialCompassCoupled == true)
        #expect(planetaryState.celestialOrientation?.hasCelestialLock == true)
        #expect(planetaryState.probabilisticEnvelope == false)

        // 3) Indexação no SecondBrainStore + busca espacial 3D + persistência atômica em disco
        let store = try SecondBrainStore(storageURL: brainIndexURL)
        let plantNode = SpatialMemoryNode(
            gsdxFilePath: gsdxURL.path,
            anchorXYZ: SIMD3<Float>(1.0, 1.5, 2.0),
            label: "Araucaria angustifolia — Parcela Sul",
            category: .plant,
            measurementsMM: ["height": 3200.0, "diameter": 480.0],
            notes: "Indivíduo saudável com assinatura térmica estável e solo úmido.",
            researchCitations: ["GBIF:2684940", "iNaturalist:araucaria-angustifolia"],
            lensRecipeHash: lensHash
        )
        let distantStructure = SpatialMemoryNode(
            gsdxFilePath: "/local/structure_north.gsdx",
            anchorXYZ: SIMD3<Float>(45.0, 2.0, -30.0),
            label: "Galpão Norte",
            category: .structure,
            measurementsMM: ["span": 12000.0]
        )
        try store.upsert(plantNode)
        try store.upsert(distantStructure)

        // Recarrega de disco para validar persistência atômica
        let reloadedStore = try SecondBrainStore.load(from: brainIndexURL)
        #expect(reloadedStore.count == 2)
        let nearbyPlants = reloadedStore.search(
            query: "araucaria",
            category: .plant,
            near: SIMD3<Float>(1.2, 1.5, 2.1),
            maxRadiusMeters: 2.0
        )
        #expect(nearbyPlants.count == 1)
        #expect(nearbyPlants[0].id == plantNode.id)
        #expect(nearbyPlants[0].lensRecipeHash == lensHash)
        #expect(nearbyPlants[0].measurementsMM["height"] == 3200.0)

        // 4) OfflineFirstResearchRouter: hit local verificado vs miss offlineUnverified (Truthmode)
        let researchRouter = OfflineFirstResearchRouter(
            secondBrain: reloadedStore,
            externalProvider: nil,
            isOnline: false
        )
        #expect(researchRouter.supportedConnectors.count == 6)
        let rpc = researchRouter.makeJSONRPCRequest(
            for: ResearchQuery(text: "Araucaria angustifolia"),
            connector: .gbif,
            requestID: "req-1"
        )
        #expect(rpc.jsonrpc == "2.0")
        #expect(rpc.method == "tools/call")

        let localHit = try await researchRouter.execute(
            query: ResearchQuery(text: "Araucaria", category: .plant, near: SIMD3<Float>(1.0, 1.5, 2.0), maxRadiusMeters: 5.0)
        )
        #expect(localHit.status == .verifiedLocalMemory)
        #expect(localHit.truthmodeVerified == true)
        #expect(localHit.matchedMemoryNodeIDs == [plantNode.id])
        #expect(localHit.citations.contains("GBIF:2684940"))

        let offlineMiss = try await researchRouter.execute(
            query: ResearchQuery(text: "Composição química de exoplaneta não catalogado")
        )
        #expect(offlineMiss.status == .offlineUnverified)
        #expect(offlineMiss.truthmodeVerified == false)
        #expect(offlineMiss.citations.isEmpty)

        // 5) LocalOnlySyncProvider (Fase 1 custo $0 / rede zero) + StoreKitGate (free vs pro, 0% paywall 2D)
        let syncProvider: any CloudSyncProvider = LocalOnlySyncProvider()
        let uploadReceipt = try await syncProvider.enqueueUpload(
            nodeID: plantNode.id,
            gsdxURL: gsdxURL,
            crc64XZ: doc.header.crc64_xz
        )
        #expect(uploadReceipt.enqueued == false)
        #expect(uploadReceipt.deferredToPhase2 == true)
        let remoteEntries = try await syncProvider.fetchRemoteIndex()
        #expect(remoteEntries.isEmpty)
        let syncStatus = await syncProvider.syncStatus()
        #expect(syncStatus.state == .localOnly)
        #expect(syncStatus.isNetworkEnabled == false)
        #expect(syncStatus.estimatedMonthlyCostUSD == 0.0)

        let gate = StoreKitGate(initialTier: .free)
        #expect(gate.uses2DPaywall == false)
        #expect(gate.isFeatureUnlocked(.gsdxCapture) == true)
        #expect(gate.isFeatureUnlocked(.universalLensBasic) == true)
        #expect(gate.isFeatureUnlocked(.parametricBOM) == false)
        #expect(gate.isFeatureUnlocked(.deepResearchMCP) == false)

        if case .requiresDiegeticUpgrade(let directive) = gate.evaluateAccess(to: .parametricBOM) {
            #expect(directive.uses2DPaywall == false)
            #expect(directive.targetPlaten == .cb06BuildFabrication)
            #expect(directive.requiredTier == .pro)
        } else {
            Issue.record("Esperava diretiva 3D diegética de upgrade para parametricBOM no tier free")
        }

        gate.setTier(.pro)
        for feature in ArborisFeature.allCases {
            #expect(gate.isFeatureUnlocked(feature) == true)
            #expect(gate.evaluateAccess(to: feature) == .granted(tier: .pro))
        }
    }
}
