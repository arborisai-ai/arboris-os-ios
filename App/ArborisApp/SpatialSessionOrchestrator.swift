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
struct MotherDropGPUUniforms {
    var viewportSize: SIMD2<Float>
    var thumbAnchorNDC: SIMD2<Float>
    var dropRadiusNDC: Float
    var dockExpansion: Float
    var smoothK: Float
    var timeSeconds: Float
    var truthmodeConfidence: Float
    var fsmState: UInt32
    var activeCapsuleCount: UInt32
    var padding0: UInt32 = 0
    var capsuleOffsetsNDC: (
        SIMD2<Float>, SIMD2<Float>, SIMD2<Float>,
        SIMD2<Float>, SIMD2<Float>, SIMD2<Float>
    )
}

/// Orquestrador de sessão espacial em 120 FPS (Genlock) conectando ARKit LiDAR, Metal Heap Zero,
/// Gota-Mãe ST0–ST8, Painéis CB-01..CB-06, IntentRouter, Lente Universal MRT, Powers of Ten,
/// Bússola J2000, Second Brain, Pesquisa MCP, CloudSync Fase 1 e StoreKitGate 3D.
@MainActor
public final class SpatialSessionOrchestrator: NSObject {
    public static let targetGenlockFPS: Int = 120
    private static let defaultArenaCapacityBytes: Int = 8 * 1024 * 1024 // 8 MB Heap Zero

    // Núcleo de silício & dados
    public let arena: MetalArenaAllocator
    public let lidarPipeline: LiDARFusionPipeline
    public private(set) var latestFusionBatch: LiDARFusionBatch?
    public private(set) var latestResolvedIntent: ResolvedIntent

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

    private let sessionStartUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var lastFrameTimestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var viewportSizePixels: SIMD2<Float> = SIMD2<Float>(1290, 2796)
    private var latestConfidence: Float = 0.98

    #if canImport(ARKit)
    public let arSession = ARSession()
    #endif

    #if canImport(Metal)
    private var metalDevice: (any MTLDevice)?
    private var commandQueue: (any MTLCommandQueue)?
    private var motherDropPipelineState: (any MTLRenderPipelineState)?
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

    /// Inicia o pipeline de captura ARKit LiDAR e sincroniza entitlements StoreKit 2 sem bloquear o frame loop.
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

    #if canImport(MetalKit)
    /// Configura o host `MTKView` em 120 FPS (Genlock) e compila o shader SDF da Gota-Mãe.
    public func attach(to mtkView: MTKView) {
        guard let device = mtkView.device ?? MTLCreateSystemDefaultDevice() else { return }
        mtkView.device = device
        mtkView.preferredFramesPerSecond = Self.targetGenlockFPS
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.clearColor = MTLClearColor(red: 0.02, green: 0.04, blue: 0.07, alpha: 1.0)
        mtkView.delegate = self

        self.metalDevice = device
        self.commandQueue = device.makeCommandQueue()
        self.motherDropPipelineState = buildMotherDropPipeline(
            device: device,
            pixelFormat: mtkView.colorPixelFormat
        )
    }
    #endif

    // MARK: - Interação na Zona do Polegar (Gota-Mãe na base — 0% HUD 2D)

    public func handleThumbProximity(normalizedBottomUp point: SIMD2<Float>) {
        guard isNearMotherDrop(point) else { return }
        applyMotherDropEvent(.hoverOrTouchProximity)
    }

    public func handleThumbSingleTap(normalizedBottomUp point: SIMD2<Float>) {
        if isNearMotherDrop(point) {
            applyMotherDropEvent(.singleTap)
        } else if motherDropController.state != .st0Quiescent {
            applyMotherDropEvent(.returnToRest)
        }
    }

    public func handleThumbDoubleTap(normalizedBottomUp point: SIMD2<Float>) {
        guard isNearMotherDrop(point) else { return }
        applyMotherDropEvent(.doubleTap)
    }

    public func handleThumbZenHold() {
        applyMotherDropEvent(.holdZen)
    }

    public func handleScalePinch(deltaDecades: Float) {
        let decision = storeKitGate.evaluateAccess(to: .powersOfTenFull)
        if case .requiresDiegeticUpgrade = decision {
            // Projeta oferta 3D diegética em CB-06 via Gota-Mãe (nunca modal 2D)
            applyMotherDropEvent(.activateCapsule(.construction))
            return
        }
        if let state = try? powersOfTenZoom.zoom(byDeltaDecades: deltaDecades, confidence: latestConfidence) {
            applyMotherDropEvent(.enterPowersOfTen(scaleExponentM: state.scaleExponentM))
        }
    }

    /// Exporta o lote LiDAR atual para `.GSDX v10-OMNI`, indexa no Second Brain e registra na fila Fase 2.
    public func exportLatestCapture(
        label: String,
        category: SpatialMemoryCategory = .object
    ) async throws -> URL? {
        guard let batch = latestFusionBatch else { return nil }
        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let fileURL = docsDir.appendingPathComponent("capture_\(UUID().uuidString).gsdx")
        try lidarPipeline.exportToGSDX(
            batch: batch,
            to: fileURL,
            scaleExponentM: powersOfTenZoom.currentState.scaleExponentM
        )
        let doc = try GSDXOmniReader().read(from: fileURL)
        let anchor = doc.splats.first.map { SIMD3<Float>($0.pos_xyz.0, $0.pos_xyz.1, $0.pos_xyz.2) } ?? .zero
        let node = SpatialMemoryNode(
            gsdxFilePath: fileURL.path,
            anchorXYZ: anchor,
            label: label,
            category: category,
            notes: "Capturado via LiDAR Truthmode (U95 = \(doc.header.truthmode_u95_mm) mm).",
            lensRecipeHash: lensEngine.recipeHash()
        )
        try secondBrain.upsert(node)
        _ = try await cloudSync.enqueueUpload(
            nodeID: node.id,
            gsdxURL: fileURL,
            crc64XZ: doc.header.crc64_xz
        )
        return fileURL
    }

    // MARK: - Internos

    private func isNearMotherDrop(_ normalizedBottomUp: SIMD2<Float>) -> Bool {
        let anchor = motherDropController.thumbAnchor
        let dx = normalizedBottomUp.x - anchor.normalizedU
        let dy = normalizedBottomUp.y - anchor.normalizedV
        return (dx * dx + dy * dy).squareRoot() <= 0.22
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
        motherDropController.updateTruthmodeTelemetry(u95Mm: batch.aggregateU95Mm)
        let total = max(1, batch.records.count)
        let detRatio = Float(batch.deterministicCount) / Float(total)
        latestConfidence = batch.hasProbabilisticEnvelope ? min(0.94, detRatio) : 0.99
    }

    #if canImport(Metal)
    private func buildMotherDropPipeline(
        device: any MTLDevice,
        pixelFormat: MTLPixelFormat
    ) -> (any MTLRenderPipelineState)? {
        guard let library = try? MetalShaderCatalog.makeLibrary(
            device: device,
            named: MetalShaderCatalog.motherDropSDFName
        ) else {
            return nil
        }
        guard let vertexFn = library.makeFunction(name: "mother_drop_vertex"),
              let fragmentFn = library.makeFunction(name: "mother_drop_sdf_fragment") else {
            return nil
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFn
        descriptor.fragmentFunction = fragmentFn
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    private func makeCurrentMotherDropUniforms() -> MotherDropGPUUniforms {
        let proj = motherDropController.liquidDockProjection
        func offsetAt(_ idx: Int) -> SIMD2<Float> {
            idx < proj.capsuleOffsetsNDC.count ? proj.capsuleOffsetsNDC[idx] : .zero
        }
        return MotherDropGPUUniforms(
            viewportSize: viewportSizePixels,
            thumbAnchorNDC: motherDropController.thumbAnchor.ndcPosition,
            dropRadiusNDC: 0.085,
            dockExpansion: proj.expansion,
            smoothK: proj.smoothMinK,
            timeSeconds: Float(ProcessInfo.processInfo.systemUptime - sessionStartUptime),
            truthmodeConfidence: latestConfidence,
            fsmState: UInt32(motherDropController.state.rawValue),
            activeCapsuleCount: UInt32(min(6, proj.visibleCapsuleCount)),
            capsuleOffsetsNDC: (
                offsetAt(0), offsetAt(1), offsetAt(2),
                offsetAt(3), offsetAt(4), offsetAt(5)
            )
        )
    }
    #endif
}

#if canImport(MetalKit)
extension SpatialSessionOrchestrator: MTKViewDelegate {
    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        viewportSizePixels = SIMD2<Float>(Float(max(1.0, size.width)), Float(max(1.0, size.height)))
    }

    public func draw(in view: MTKView) {
        // Heap Zero (0.00 B/frame): reseta arena linear em O(1) no início de cada frame 120 Hz
        arena.resetFrame()

        let now = ProcessInfo.processInfo.systemUptime
        let dt = Float(max(0.001, min(0.05, now - lastFrameTimestamp)))
        lastFrameTimestamp = now
        platenSystem.sync(
            with: motherDropController,
            overrideIntent: latestResolvedIntent.spatialIntent,
            deltaTime: dt
        )

        guard let commandBuffer = commandQueue?.makeCommandBuffer(),
              let passDescriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return
        }

        if let pipeline = motherDropPipelineState {
            var uniforms = makeCurrentMotherDropUniforms()
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MotherDropGPUUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
#endif

#if canImport(ARKit)
extension SpatialSessionOrchestrator: ARSessionDelegate {
    /// Extrai amostras `sceneDepth` de forma síncrona e livre de data-races (Swift 6 Strict Concurrency),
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
