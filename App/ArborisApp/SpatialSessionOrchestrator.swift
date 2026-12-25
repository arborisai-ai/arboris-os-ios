import Foundation
import os
import GSDXOmni
import GSDXOmniC
import MetalEngine
import SpatialUI
import IntentAndResearch
import Monetization
#if canImport(ARKit)
import ARKit
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(CoreLocation)
import CoreLocation
#endif
#if canImport(Metal)
import Metal
#endif
#if canImport(MetalKit)
import MetalKit
#endif
#if canImport(UIKit)
import UIKit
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
/// (Heap Zero), `VisionCoreMLBridge` (Neural Engine <= 2 Hz offline), Gota-Mãe ST0–ST8,
/// Painéis CB-01..CB-06, IntentRouter, Lente Universal MRT, Powers of Ten, Bússola J2000,
/// Second Brain, Pesquisa MCP ao vivo, CloudSync Fase 1, StoreKitGate 3D, Voz Full-Duplex e Exportação `.GSDX`.
@MainActor
public final class SpatialSessionOrchestrator: NSObject {
    nonisolated private static let logger = Logger(subsystem: "ai.arboris.os", category: "SpatialSessionOrchestrator")
    public static let targetGenlockFPS: Int = 120
    private static let defaultArenaCapacityBytes: Int = 8 * 1024 * 1024 // 8 MB Heap Zero
    private var isSessionActive: Bool = false

    // Núcleo de silício & dados
    public let arena: MetalArenaAllocator
    public let lidarPipeline: LiDARFusionPipeline
    public let bomExporter: GSDXBOMExporter
    public private(set) var latestFusionBatch: LiDARFusionBatch?
    public private(set) var lastPersistedGSDXURL: URL?
    public private(set) var latestResolvedIntent: ResolvedIntent
    public private(set) var latestResearchResult: ResearchResult?
    public private(set) var latestVisualClassification: VisualClassificationResult?
    public private(set) var currentTruthmodeConfidence: Float = 0.98

    // Interface Espacial 0% HUD 2D + Seleção Raycast 3D
    public private(set) var motherDropController: MotherDropController
    public private(set) var platenSystem: MagneticPlatenSystem
    public private(set) var selectedPlatenID: PlatenID?
    public private(set) var selectedAnchorID: UUID?
    public let haptics: HapticAcousticsEngine

    private var latestInverseViewProjection: SpatialMatrix4x4 = .identity
    private var latestCameraWorldPosition: SIMD3<Float> = .zero
    private var lensCycleIndex: Int = 0

    // Cognição, Lente Universal & Escala Infinita
    public let intentRouter: IntentRouter
    public private(set) var lensEngine: UniversalLensEngine
    public private(set) var powersOfTenZoom: PowersOfTenZoom
    public let celestialCompass: CelestialCompassJ2000

    // Memória, Pesquisa MCP ao vivo (APIs abertas $0/mês), Sincronização Fase 1 & Monetização 3D
    public let secondBrain: SecondBrainStore
    public let researchRouter: OfflineFirstResearchRouter
    public let liveMCPClient: LiveMCPResearchClient
    public let cloudSync: LocalOnlySyncProvider
    public let storeKitGate: StoreKitGate

    #if canImport(ARKit)
    public let arSession = ARSession()
    #endif

    #if canImport(CoreLocation)
    private let locationManager = CLLocationManager()
    #endif

    #if canImport(MetalKit) && canImport(ARKit)
    public private(set) var liveRenderer: MetalLiveRenderer?
    #endif

    #if canImport(Speech) && canImport(AVFoundation)
    public let voiceBridge: VoiceIntentBridge
    #endif

    #if canImport(Vision) && canImport(CoreVideo)
    public nonisolated let visionBridge = VisionCoreMLBridge()
    #endif

    #if canImport(UIKit)
    public let shareCoordinator: GSDXShareCoordinator
    #endif

    public override init() {
        self.arena = MetalArenaAllocator.makeSafeDefault(preferredBytes: Self.defaultArenaCapacityBytes)
        self.lidarPipeline = LiDARFusionPipeline()
        self.bomExporter = GSDXBOMExporter()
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
        self.secondBrain = (try? SecondBrainStore(storageURL: indexURL)) ?? SecondBrainStore.inMemory()
        self.liveMCPClient = LiveMCPResearchClient(
            secondBrain: self.secondBrain,
            transport: URLSessionHTTPTransport(),
            isOnline: true
        )
        self.researchRouter = OfflineFirstResearchRouter(
            secondBrain: self.secondBrain,
            externalProvider: self.liveMCPClient,
            isOnline: true
        )
        self.cloudSync = LocalOnlySyncProvider()
        self.storeKitGate = StoreKitGate(initialTier: .free)
        self.latestResolvedIntent = self.intentRouter.route(thumb: ThumbSignal(controller: self.motherDropController))

        #if canImport(Speech) && canImport(AVFoundation)
        self.voiceBridge = VoiceIntentBridge()
        #endif

        #if canImport(UIKit)
        self.shareCoordinator = GSDXShareCoordinator()
        #endif

        super.init()
        self.platenSystem.sync(with: self.motherDropController)
        wireVoiceBridge()
    }

    /// Inicia ARKit LiDAR e ativa captura de Voz Full-Duplex com permissões assíncronas sequenciais.
    /// StoreKit 2 não é consultado automaticamente no boot para evitar popup da Conta Apple em builds sideloaded.
    public func startSession() {
        guard !isSessionActive else { return }
        isSessionActive = true

        haptics.prepareEngineIfSupported()

        Task { @MainActor [weak self] in
            guard let self, self.isSessionActive else { return }

            #if canImport(ARKit) && canImport(AVFoundation)
            var cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
            if cameraStatus == .notDetermined {
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                cameraStatus = granted ? .authorized : .denied
            }
            guard self.isSessionActive else { return }
            if cameraStatus == .authorized {
                self.runARSession()
            } else {
                Self.logger.notice("Câmera não autorizada (status=\(String(describing: cameraStatus), privacy: .public)). ARSession não iniciada.")
            }
            #elseif canImport(ARKit)
            self.runARSession()
            #endif

            #if canImport(Speech) && canImport(AVFoundation)
            guard self.isSessionActive else { return }
            await self.voiceBridge.requestAuthorizationAndStartAsync()
            #endif
        }
    }

    #if canImport(StoreKit)
    /// Sincronização manual de entitlements StoreKit 2 (chamada exclusivamente sob ação explícita do operador).
    @discardableResult
    public func refreshStoreKitEntitlementsOnUserRequest() async -> ArborisTier {
        await storeKitGate.refreshEntitlementsFromStoreKit()
    }
    #endif

    #if canImport(ARKit)
    private func runARSession() {
        arSession.delegate = self
        guard ARWorldTrackingConfiguration.isSupported else {
            Self.logger.notice("ARWorldTrackingConfiguration não suportado neste dispositivo.")
            return
        }
        let configuration = ARWorldTrackingConfiguration()
        #if canImport(CoreLocation)
        let locStatus = locationManager.authorizationStatus
        let isLocationAuthorized = (locStatus == .authorizedWhenInUse || locStatus == .authorizedAlways)
        configuration.worldAlignment = isLocationAuthorized ? .gravityAndHeading : .gravity
        #else
        configuration.worldAlignment = .gravity
        #endif
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            configuration.frameSemantics.insert(.smoothedSceneDepth)
        } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        arSession.run(configuration)
    }
    #endif

    public func pauseSession() {
        isSessionActive = false
        #if canImport(ARKit)
        arSession.pause()
        #endif
        #if canImport(Speech) && canImport(AVFoundation)
        voiceBridge.stopListening()
        voiceBridge.interruptForBargeIn()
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

    public func updateLiveCameraFrame(
        inverseViewProjection: SpatialMatrix4x4,
        cameraWorldPosition: SIMD3<Float>
    ) {
        latestInverseViewProjection = inverseViewProjection
        latestCameraWorldPosition = cameraWorldPosition
    }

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

    // MARK: - Percepção Visual On-Device (Neural Engine <= 2 Hz)

    /// Integra a classificação visual offline ao `IntentRouter` sob corte estrito `#TRUTHMODE`.
    public func handleVisualClassification(_ result: VisualClassificationResult) {
        latestVisualClassification = result

        guard motherDropController.state != .st0Quiescent,
              motherDropController.state != .st4ZenSilence else {
            return
        }

        let visionSignal = VisionSignal(
            focusedObjectLabel: result.rawIdentifier,
            confidence: result.confidence
        )
        let resolved = intentRouter.route(
            vision: visionSignal,
            thumb: ThumbSignal(controller: motherDropController)
        )
        latestResolvedIntent = resolved

        if result.truthmodeVerified {
            _ = try? lensEngine.select(lens: result.recommendedLens)
        }
    }

    // MARK: - Gestos reais na Zona do Polegar & Raycast 3D Direto (0% HUD 2D)

    public func handleThumbProximity(normalizedBottomUp point: SIMD2<Float>) {
        interruptVoiceIfActive()
        guard isNearMotherDrop(point) else { return }
        applyMotherDropEvent(.hoverOrTouchProximity)
    }

    /// Toques na zona do polegar controlam exclusivamente a Gota-Mãe;
    /// toques fora da zona do polegar disparam `SpatialRaycaster.pick(...)` sobre CB-01..CB-06 e âncoras 3D.
    public func handleThumbSingleTap(normalizedBottomUp point: SIMD2<Float>) {
        interruptVoiceIfActive()
        if isNearMotherDrop(point) {
            if motherDropController.state == .st7UltraScan {
                finishUltraScanAndPersistGSDX()
                return
            }
            applyMotherDropEvent(.singleTap)
            return
        }

        handleSpatialRaycastTap(normalizedBottomUp: point)
    }

    /// Executa Raycast 3D sobre os painéis curvos `CB-01..CB-06` e âncoras próximas do `SecondBrainStore`.
    @discardableResult
    public func handleSpatialRaycastTap(normalizedBottomUp point: SIMD2<Float>) -> SpatialHitResult {
        let ray = SpatialRaycaster.unproject(
            normalizedPoint: point,
            inverseViewProjection: latestInverseViewProjection
        )
        let nearbyAnchors = secondBrain
            .search(near: latestCameraWorldPosition, maxRadiusMeters: 25.0)
            .map { SpatialAnchorTarget(id: $0.id, worldPosition: $0.anchorXYZ.simd) }

        let hit = SpatialRaycaster.pick(
            ray: ray,
            motherDropState: motherDropController.state,
            activePlatens: platenSystem.materializedPlatens,
            anchors: nearbyAnchors
        )

        switch hit {
        case .platen(let platenID, _):
            selectedPlatenID = platenID
            selectedAnchorID = nil
            dispatchPlatenAction(platenID)

        case .brainAnchor(let nodeID, _):
            selectedAnchorID = nodeID
            selectedPlatenID = nil
            haptics.play(.radialMenuBloom)
            if let node = secondBrain.node(id: nodeID) {
                let query = ResearchQuery(text: node.label, category: node.category)
                let mcpClient = liveMCPClient
                Task { [weak self] in
                    guard let self else { return }
                    if let result = try? await mcpClient.execute(query: query) {
                        self.latestResearchResult = result
                        self.speakResearchResponse(result)
                    }
                }
            }

        case .none:
            selectedPlatenID = nil
            selectedAnchorID = nil
            if motherDropController.state != .st0Quiescent {
                applyMotherDropEvent(.returnToRest)
            }
        }

        return hit
    }

    private func dispatchPlatenAction(_ platenID: PlatenID) {
        switch platenID {
        case .cb01CaptureTruthmode:
            haptics.play(.metrologyCompass)
            let u95 = String(format: "%.2f", Double(motherDropController.truthmodeU95Mm))
            let stateMsg = currentTruthmodeConfidence >= 0.95 ? "determinístico" : "envelope probabilístico"
            speakShortCue("Incerteza LiDAR U95 de \(u95) milímetros, modo \(stateMsg).")

        case .cb02MetrologyBOM:
            haptics.play(.radialMenuBloom)
            cycleUniversalLensRecipe()

        case .cb03UniversalLens:
            haptics.play(.powersOfTenDetent)
            cycleUniversalLensRecipe()
            if let nextZoom = try? powersOfTenZoom.zoom(
                byDeltaDecades: 1.0,
                confidence: currentTruthmodeConfidence
            ) {
                _ = try? motherDropController.handle(.enterPowersOfTen(scaleExponentM: nextZoom.scaleExponentM))
            }

        case .cb04ResearchKnowledge, .cb05SecondBrainGraph:
            haptics.play(.radialMenuBloom)

        case .cb06BuildFabrication:
            haptics.play(.lidarUltraScan)
            switch storeKitGate.evaluateAccess(to: .parametricBOM) {
            case .granted:
                shareLatestVerifiedGSDX()
            case .requiresDiegeticUpgrade:
                // 0% paywall 2D: sinalização diegética 3D no painel CB-06 + voz curta
                speakShortCue("Exportação BOM paramétrica disponível no plano Pro via controle espacial CB-06.")
            }
        }
    }

    private func cycleUniversalLensRecipe() {
        lensCycleIndex = (lensCycleIndex + 1) % 4
        switch lensCycleIndex {
        case 0:
            _ = try? lensEngine.select(lens: .ndtCAD)
        case 1:
            _ = try? lensEngine.blend(weights: [.botanySoil: 0.6, .emThermal: 0.4])
        case 2:
            _ = try? lensEngine.select(lens: .mineralogy)
        default:
            _ = try? lensEngine.select(lens: .emThermal)
        }
    }

    private func speakShortCue(_ text: String) {
        #if canImport(Speech) && canImport(AVFoundation)
        voiceBridge.speakShortResponse(text)
        #else
        _ = text
        #endif
    }

    public func handleThumbDoubleTap(normalizedBottomUp point: SIMD2<Float>) {
        interruptVoiceIfActive()
        guard isNearMotherDrop(point) else { return }
        if motherDropController.state == .st7UltraScan {
            finishUltraScanAndPersistGSDX()
        }
        applyMotherDropEvent(.doubleTap)
    }

    public func handleThumbLongPressUltraScan(normalizedBottomUp point: SIMD2<Float>) {
        interruptVoiceIfActive()
        guard isNearMotherDrop(point) else {
            applyMotherDropEvent(.holdZen)
            return
        }
        if motherDropController.state == .st7UltraScan {
            finishUltraScanAndPersistGSDX()
            return
        }
        if motherDropController.state == .st0Quiescent || motherDropController.state == .st4ZenSilence {
            applyMotherDropEvent(.hoverOrTouchProximity)
        }
        applyMotherDropEvent(.startUltraScan)
    }

    public func handleScalePinch(deltaDecades: Float) {
        interruptVoiceIfActive()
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

    // MARK: - Voz Full-Duplex -> IntentRouter -> MCP / Exportação

    public func handleVoiceTranscript(_ transcript: String, confidence: Float, isFinal: Bool) {
        let visionCue: VisionSignal? = latestVisualClassification.map {
            VisionSignal(focusedObjectLabel: $0.rawIdentifier, confidence: $0.confidence)
        }
        let resolved = intentRouter.route(
            vision: visionCue,
            voice: VoiceSignal(transcript: transcript, confidence: confidence),
            thumb: ThumbSignal(controller: motherDropController)
        )
        latestResolvedIntent = resolved
        applyLensRecommendation(resolved.lensRecommendation)

        if resolved.spatialIntent != .none {
            if motherDropController.state == .st0Quiescent || motherDropController.state == .st4ZenSilence {
                applyMotherDropEvent(.hoverOrTouchProximity)
            }
            if motherDropController.state != .st6ActiveCapsule {
                applyMotherDropEvent(.activateCapsule(resolved.spatialIntent))
            }
            platenSystem.sync(with: motherDropController, overrideIntent: resolved.spatialIntent)
        }

        guard isFinal else { return }

        let lower = transcript.lowercased()
        if lower.contains("exportar") || lower.contains("compartilhar") || lower.contains("share") {
            shareLatestVerifiedGSDX()
            return
        }

        if resolved.kind == .research || resolved.kind == .identify {
            let query = ResearchQuery(text: transcript)
            let mcpClient = liveMCPClient
            Task { [weak self] in
                guard let self else { return }
                if let result = try? await mcpClient.execute(query: query) {
                    self.latestResearchResult = result
                    self.speakResearchResponse(result)
                }
            }
        }
    }

    public func shareLatestVerifiedGSDX() {
        #if canImport(UIKit)
        guard let url = lastPersistedGSDXURL else { return }
        _ = try? shareCoordinator.presentNativeShareSheet(for: url)
        #endif
    }

    /// Encerra ST7 Ultra-Scan, persiste `.GSDX v10-OMNI` em `Documents/`, valida `CRC-64/XZ`
    /// e indexa no `SecondBrainStore` (só usa rótulo visual automático se `truthmodeVerified == true`).
    public func finishUltraScanAndPersistGSDX(
        label: String = "Captura LiDAR Truthmode",
        category: SpatialMemoryCategory = .scenario
    ) {
        let capturedBatch = latestFusionBatch
        let verifiedVisual = latestVisualClassification.flatMap { $0.truthmodeVerified ? $0 : nil }
        applyMotherDropEvent(.returnToRest)

        guard let batch = capturedBatch else { return }
        let resolvedLabel = verifiedVisual.map { "\($0.rawIdentifier) (\(Int(Date().timeIntervalSince1970)))" }
            ?? "\(label) (\(Int(Date().timeIntervalSince1970)))"
        let resolvedCategory = verifiedVisual?.mappedCategory ?? category

        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.persistGSDXCapture(
                batch: batch,
                label: resolvedLabel,
                category: resolvedCategory
            )
        }
    }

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

    private func wireVoiceBridge() {
        #if canImport(Speech) && canImport(AVFoundation)
        voiceBridge.onTranscript = { [weak self] transcript, confidence, isFinal in
            self?.handleVoiceTranscript(transcript, confidence: confidence, isFinal: isFinal)
        }
        #endif
    }

    private func interruptVoiceIfActive() {
        #if canImport(Speech) && canImport(AVFoundation)
        voiceBridge.interruptForBargeIn()
        #endif
    }

    private func speakResearchResponse(_ result: ResearchResult) {
        #if canImport(Speech) && canImport(AVFoundation)
        if result.truthmodeVerified {
            voiceBridge.speakShortResponse(result.summary)
        } else {
            voiceBridge.speakShortResponse("Sem confirmação verificada offline no momento.")
        }
        #else
        _ = result
        #endif
    }

    private func applyLensRecommendation(_ recommendation: LensRecommendation) {
        switch recommendation {
        case .none:
            break
        case .select(let capability):
            _ = try? lensEngine.select(lens: capability)
        case .blend(let weights):
            _ = try? lensEngine.blend(weights: weights)
        case .setPowersOfTen(let exponent), .coupleCelestialCompass(let exponent):
            _ = try? powersOfTenZoom.setScale(exponentM: exponent, confidence: currentTruthmodeConfidence)
        }
    }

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
    /// Extrai amostras reais de `sceneDepth` e dispara classificação visual Neural Engine (<= 2 Hz)
    /// fora da thread principal e sem violar o budget de 8.33 ms do render loop 120 FPS.
    public nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        _ = session

        #if canImport(Vision) && canImport(CoreVideo)
        visionBridge.submitFrameIfReady(pixelBuffer: frame.capturedImage) { [weak self] classification in
            Task { @MainActor [weak self] in
                self?.handleVisualClassification(classification)
            }
        }
        #endif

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

    public nonisolated func session(_ session: ARSession, didFailWithError error: any Error) {
        _ = session
        Self.logger.error("ARSession falhou com erro: \(error.localizedDescription, privacy: .public)")
    }

    public nonisolated func sessionWasInterrupted(_ session: ARSession) {
        _ = session
        Self.logger.notice("ARSession interrompida pelo sistema.")
    }
}
#endif
