import Foundation
import GSDXOmni
import GSDXOmniC
import MetalEngine
import SpatialUI
import IntentAndResearch
import Monetization
#if canImport(ARKit)
import ARKit
#endif
#if canImport(Metal)
import Metal
#endif
#if canImport(MetalKit)
import MetalKit
#endif

/// Uniforms binários alinhados ao layout de `MotherDropUniforms` em `MotherDropSDF.metal`.
public struct MotherDropGPUUniforms {
    public var viewportSize: SIMD2<Float>
    public var thumbAnchorNDC: SIMD2<Float>
    public var dropRadiusNDC: Float
    public var dockExpansion: Float
    public var smoothK: Float
    public var timeSeconds: Float
    public var truthmodeConfidence: Float
    public var fsmState: UInt32
    public var activeCapsuleCount: UInt32
    public var padding0: UInt32 = 0
    public var capsuleOffsetsNDC: (
        SIMD2<Float>, SIMD2<Float>, SIMD2<Float>,
        SIMD2<Float>, SIMD2<Float>, SIMD2<Float>
    )
}

/// Orquestrador de sessão espacial em 120 FPS (Genlock) conectando ARKit LiDAR, `MetalLiveRenderer`
/// (Heap Zero), Gota-Mãe ST0–ST8, Painéis CB-01..CB-06, IntentRouter, Lente Universal MRT,
/// Powers of Ten, Bússola J2000, Second Brain, Pesquisa MCP, CloudSync Fase 1 e StoreKitGate 3D.
@MainActor
public final class SpatialSessionOrchestrator: NSObject {
    public static let targetGenlockFPS: Int = 120
    private static let defaultArenaCapacityBytes: Int = 8 * 1024 * 1024 // 8 MB Heap Zero

    // Núcleo de silício & dados
    public let arena: MetalArenaAllocator
    public let lidarPipeline: LiDARFusionPipeline
    public private(set) var latestFusionBatch: LiDARFusionBatch?
    public private(set) var lastPersistedGSDXURL: URL?
    public private(set) var latestResolvedIntent: ResolvedIntent
    public private(set) var currentTruthmodeConfidence: Float = 0.98

    // Interface Espacial 0% HUD 2D
    public private(set) var motherDropController: MotherDropController
    public private(set) var platenSystem: MagneticPlatenSystem
    public let haptics: HapticAcousticsEngine

    // Cognição, Lente Universal & Escala Infinita
    public let intentRouter: IntentRouter
    public private(set) var lensEngine: UniversalLensEngine
    public private(set) var powersOfTenZoom: PowersOfTenZoom
    public let celestialCompass: CelestialCompassJ2000

    // Memória, Pesquisa MCP, Sincronização Fase 1 & Monetização 3D
    public let secondBrain: SecondBrainStore
    public let researchRouter: OfflineFirstResearchRouter
    public let cloudSync: LocalOnlySyncProvider
    public let storeKitGate: StoreKitGate

    #if canImport(ARKit)
    public let arSession = ARSession()
    #endif

    #if canImport(MetalKit) && canImport(ARKit)
    public private(set) var liveRenderer: MetalLiveRenderer?
    #endif

    public override init() {
        self.arena = (try? MetalArenaAllocator(capacityBytes: Self.defaultArenaCapacityBytes))
            ?? (try! MetalArenaAllocator(capacityBytes: 65_536))
        self.lidarPipeline = LiDARFusionPipeline()
        self.motherDropController = MotherDropController(handedness: .center, truthmodeU95Mm: 0.5)
        self.platenSystem = MagneticPlatenSystem()
        self.haptics = HapticAcousticsEngine()
        self.intentRouter = IntentRouter()
        self.lensEngine = UniversalLensEngine(initialLens: .ndtCAD)
        self.celestialCompass = CelestialCompassJ2000()
        self.powersOfTenZoom = PowersOfTenZoom(initialExponentM: 0.0, compass: self.celestialCompass)

        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let indexURL = docsDir.appendingPathComponent("arboris_second_brain.json")
        self.secondBrain = (try? SecondBrainStore(storageURL: indexURL)) ?? (try! SecondBrainStore())
        self.researchRouter = OfflineFirstResearchRouter(
            secondBrain: self.secondBrain,
            externalProvider: nil,
            isOnline: false
        )
        self.cloudSync = LocalOnlySyncProvider()
        self.storeKitGate = StoreKitGate(initialTier: .free)
        self.latestResolvedIntent = self.intentRouter.route(thumb: ThumbSignal(controller: self.motherDropController))

        super.init()
        self.platenSystem.sync(with: self.motherDropController)
    }

    /// Inicia o pipeline de captura ARKit LiDAR e sincroniza entitlements StoreKit 2.
    public func startSession() {
        #if canImport(ARKit)
        arSession.delegate = self
        if ARWorldTrackingConfiguration.isSupported {
            let configuration = ARWorldTrackingConfiguration()
            configuration.worldAlignment = .gravityAndHeading
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
                configuration.frameSemantics.insert(.smoothedSceneDepth)
            } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
                configuration.frameSemantics.insert(.sceneDepth)
            }
            arSession.run(configuration)
        }
        #endif

        #if canImport(StoreKit)
        Task { [storeKitGate] in
            _ = await storeKitGate.refreshEntitlementsFromStoreKit()
        }
        #endif
    }

    public func pauseSession() {
        #if canImport(ARKit)
        arSession.pause()
        #endif
    }

    #if canImport(MetalKit) && canImport(ARKit)
    /// Conecta o `MTKView` em tela cheia ao `MetalLiveRenderer` em 120 FPS (Genlock).
    public func attach(to mtkView: MTKView) {
        self.liveRenderer = MetalLiveRenderer(orchestrator: self, mtkView: mtkView)
    }

    /// Retorna o `ARFrame` mais recente da `ARSession` para consumo direto no render loop 120 Hz.
    public func latestARFrame() -> ARFrame? {
        arSession.currentFrame
    }
    #endif

    // MARK: - Ciclo 120 FPS & Telemetria Truthmode

    public func stepSpatialSimulation(deltaTime: Float) {
        platenSystem.sync(
            with: motherDropController,
            overrideIntent: latestResolvedIntent.spatialIntent,
            deltaTime: deltaTime
        )
    }

    public func recordLiveFrameTelemetry(u95Mm: Float, totalSamples: Int, probabilisticCount: Int) {
        motherDropController.updateTruthmodeTelemetry(u95Mm: u95Mm)
        let safeTotal = max(1, totalSamples)
        let detRatio = Float(max(0, safeTotal - probabilisticCount)) / Float(safeTotal)
        currentTruthmodeConfidence = probabilisticCount > 0 ? min(0.94, detRatio) : 0.99
    }

    public func makeMotherDropGPUUniforms(
        viewportSize: SIMD2<Float>,
        elapsedSeconds: Float
    ) -> MotherDropGPUUniforms {
        let proj = motherDropController.liquidDockProjection
        func offsetAt(_ idx: Int) -> SIMD2<Float> {
            idx < proj.capsuleOffsetsNDC.count ? proj.capsuleOffsetsNDC[idx] : .zero
        }
        return MotherDropGPUUniforms(
            viewportSize: viewportSize,
            thumbAnchorNDC: motherDropController.thumbAnchor.ndcPosition,
            dropRadiusNDC: 0.085,
            dockExpansion: proj.expansion,
            smoothK: proj.smoothMinK,
            timeSeconds: elapsedSeconds,
            truthmodeConfidence: currentTruthmodeConfidence,
            fsmState: UInt32(motherDropController.state.rawValue),
            activeCapsuleCount: UInt32(min(6, proj.visibleCapsuleCount)),
            capsuleOffsetsNDC: (
                offsetAt(0), offsetAt(1), offsetAt(2),
                offsetAt(3), offsetAt(4), offsetAt(5)
            )
        )
    }

    // MARK: - Gestos reais na Zona do Polegar (Gota-Mãe na base — 0% HUD 2D)

    public func handleThumbProximity(normalizedBottomUp point: SIMD2<Float>) {
        guard isNearMotherDrop(point) else { return }
        applyMotherDropEvent(.hoverOrTouchProximity)
    }

    /// Toque simples na Gota-Mãe -> ST2 Menu Radial (ou encerra ST7 Ultra-Scan gravando `.GSDX`).
    public func handleThumbSingleTap(normalizedBottomUp point: SIMD2<Float>) {
        if motherDropController.state == .st7UltraScan {
            finishUltraScanAndPersistGSDX()
            return
        }
        if isNearMotherDrop(point) {
            applyMotherDropEvent(.singleTap)
        } else if motherDropController.state != .st0Quiescent {
            applyMotherDropEvent(.returnToRest)
        }
    }

    /// Duplo toque na Gota-Mãe -> ST3 Bússola Celestial J2000 / Metrologia.
    public func handleThumbDoubleTap(normalizedBottomUp point: SIMD2<Float>) {
        guard isNearMotherDrop(point) else { return }
        if motherDropController.state == .st7UltraScan {
            finishUltraScanAndPersistGSDX()
        }
        applyMotherDropEvent(.doubleTap)
    }

    /// Toque longo na zona do polegar -> inicia ou encerra ST7 Ultra-Scan LiDAR.
    /// Ao encerrar ST7, grava o `.GSDX v10-OMNI` em `Documents/`, valida via `GSDXOmniReader`
    /// e indexa automaticamente no `SecondBrainStore`.
    public func handleThumbLongPressUltraScan(normalizedBottomUp point: SIMD2<Float>) {
        guard isNearMotherDrop(point) else {
            applyMotherDropEvent(.holdZen)
            return
        }
        if motherDropController.state == .st7UltraScan {
            finishUltraScanAndPersistGSDX()
            return
        }
        // Respeita o grafo estrito da FSM ST0–ST8 despertando ST0/ST4 -> ST1 antes de ST7
        if motherDropController.state == .st0Quiescent || motherDropController.state == .st4ZenSilence {
            applyMotherDropEvent(.hoverOrTouchProximity)
        }
        applyMotherDropEvent(.startUltraScan)
    }

    /// Pinça -> Zoom Infinito *Powers of Ten* (`10^-9 m` a `10^+11 m`).
    public func handleScalePinch(deltaDecades: Float) {
        let decision = storeKitGate.evaluateAccess(to: .powersOfTenFull)
        if case .requiresDiegeticUpgrade = decision {
            if motherDropController.state == .st0Quiescent || motherDropController.state == .st4ZenSilence {
                applyMotherDropEvent(.hoverOrTouchProximity)
            }
            applyMotherDropEvent(.activateCapsule(.construction))
            return
        }
        if let state = try? powersOfTenZoom.zoom(
            byDeltaDecades: deltaDecades,
            confidence: currentTruthmodeConfidence
        ) {
            if motherDropController.state == .st0Quiescent || motherDropController.state == .st4ZenSilence {
                applyMotherDropEvent(.hoverOrTouchProximity)
            }
            applyMotherDropEvent(.enterPowersOfTen(scaleExponentM: state.scaleExponentM))
        }
    }

    /// Encerra ST7 Ultra-Scan, persiste `.GSDX v10-OMNI` em `Documents/`, valida `CRC-64/XZ`
    /// via `GSDXOmniReader` e indexa automaticamente no `SecondBrainStore`.
    public func finishUltraScanAndPersistGSDX(
        label: String = "Captura LiDAR Truthmode",
        category: SpatialMemoryCategory = .scenario
    ) {
        let capturedBatch = latestFusionBatch
        applyMotherDropEvent(.returnToRest)

        guard let batch = capturedBatch else { return }
        let timestampLabel = "\(label) (\(Int(Date().timeIntervalSince1970)))"
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.persistGSDXCapture(
                batch: batch,
                label: timestampLabel,
                category: category
            )
        }
    }

    /// Grava `.GSDX v10-OMNI` real em `Documents/`, valida leitura `mmap` + `CRC-64/XZ` e indexa no Second Brain.
    public func persistGSDXCapture(
        batch: LiDARFusionBatch,
        label: String,
        category: SpatialMemoryCategory = .object
    ) async throws -> URL {
        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let fileURL = docsDir.appendingPathComponent("arboris_\(UUID().uuidString).gsdx")

        try lidarPipeline.exportToGSDX(
            batch: batch,
            to: fileURL,
            scaleExponentM: powersOfTenZoom.currentState.scaleExponentM
        )

        // Validação imediata pós-gravação (mmap + integridade CRC-64/XZ)
        let verifiedDoc = try GSDXOmniReader().read(from: fileURL)
        let anchor = verifiedDoc.splats.first.map {
            SIMD3<Float>($0.pos_xyz.0, $0.pos_xyz.1, $0.pos_xyz.2)
        } ?? .zero

        let node = SpatialMemoryNode(
            gsdxFilePath: fileURL.path,
            anchorXYZ: anchor,
            label: label,
            category: category,
            notes: "Captura real LiDAR Truthmode (splats=\(verifiedDoc.splats.count), U95=\(verifiedDoc.header.truthmode_u95_mm) mm).",
            lensRecipeHash: lensEngine.recipeHash()
        )
        try secondBrain.upsert(node)
        _ = try await cloudSync.enqueueUpload(
            nodeID: node.id,
            gsdxURL: fileURL,
            crc64XZ: verifiedDoc.header.crc64_xz
        )
        lastPersistedGSDXURL = fileURL
        return fileURL
    }

    // MARK: - Internos

    private func isNearMotherDrop(_ normalizedBottomUp: SIMD2<Float>) -> Bool {
        let anchor = motherDropController.thumbAnchor
        let dx = normalizedBottomUp.x - anchor.normalizedU
        let dy = normalizedBottomUp.y - anchor.normalizedV
        return (dx * dx + dy * dy).squareRoot() <= 0.24
    }

    private func applyMotherDropEvent(_ event: MotherDropEvent) {
        if let nextState = try? motherDropController.handle(event) {
            haptics.playTransition(to: nextState)
            latestResolvedIntent = intentRouter.route(thumb: ThumbSignal(controller: motherDropController))
            platenSystem.sync(with: motherDropController, overrideIntent: latestResolvedIntent.spatialIntent)
        }
    }

    private func ingestFusionBatch(_ batch: LiDARFusionBatch) {
        latestFusionBatch = batch
        recordLiveFrameTelemetry(
            u95Mm: batch.aggregateU95Mm,
            totalSamples: batch.records.count,
            probabilisticCount: batch.probabilisticCount
        )
    }
}

#if canImport(ARKit)
extension SpatialSessionOrchestrator: ARSessionDelegate {
    /// Extrai amostras reais de `sceneDepth` de forma síncrona (Swift 6 Strict Concurrency),
    /// encaminhando apenas o lote `Sendable` `LiDARFusionBatch` para o ator principal.
    public nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        _ = session
        let pipeline = LiDARFusionPipeline()
        guard let extracted = try? pipeline.extractSamples(from: frame, stride: 8),
              !extracted.samples.isEmpty,
              let batch = try? pipeline.fuse(
                samples: extracted.samples,
                intrinsics: extracted.intrinsics,
                pose: extracted.pose
              ) else {
            return
        }
        Task { @MainActor [weak self] in
            self?.ingestFusionBatch(batch)
        }
    }
}
#endif
