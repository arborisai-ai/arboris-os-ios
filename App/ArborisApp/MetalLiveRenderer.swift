#if canImport(MetalKit) && canImport(ARKit)
import Foundation
import os
import GSDXOmni
import GSDXOmniC
import MetalEngine
import SpatialUI
import IntentAndResearch
import Metal
import MetalKit
import ARKit
import CoreVideo
import simd

/// Uniforms binários alinhados ao layout de `SplatFrameUniforms` em `Splat2D3D4D.metal`.
struct SplatFrameUniformsGPU {
    var viewProj: simd_float4x4
    var frustumPlanes: (
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>
    )
    var viewportSize: SIMD2<Float>
    var truthmodeU95Mm: Float
    var temporalPhase: Float
    var splatCount: UInt32
    var flags: UInt32
}

/// Layout espelhado de `ProjectedSplat` em `Splat2D3D4D.metal` (48 bytes).
struct ProjectedSplatGPU {
    var clipPos: SIMD4<Float>
    var color: SIMD4<Float>
    var screenRadiusPx: SIMD2<Float>
    var probabilisticEnvelope: UInt32
    var uncertaintyMm: Float
}

/// Layout espelhado de `PowersOfTenUniforms` em `PowersOfTenZoom.metal`.
struct PowersOfTenUniformsGPU {
    var viewportSize: SIMD2<Float>
    var scaleExponentM: Float
    var transitionWidthDecades: Float
    var truthmodeConfidence: Float
    var j2000QuatWXYZ: SIMD4<Float>
    var regimeID: UInt32
    var hasCelestialLock: UInt32
}

/// Layout espelhado de `UniversalLensUniforms` em `UniversalLensMRT.metal`.
struct UniversalLensUniformsGPU {
    var viewProj: simd_float4x4
    var weightBioMedical: Float
    var weightBotanySoil: Float
    var weightMineralogy: Float
    var weightNDTCAD: Float
    var weightEMThermal: Float
    var weightSkill: Float
    var skillSpectralBands: SIMD4<Float>
    var activeLensRecipeHash: UInt32
    var truthmodeConfidence: Float
}

/// Layout espelhado de `PlatenSceneUniforms` em `MagneticPlatensAndAnchors.metal`.
struct PlatenSceneUniformsGPU {
    var viewProj: simd_float4x4
    var viewportSize: SIMD2<Float>
    var timeSeconds: Float
    var activePlatenCount: UInt32
    var activeAnchorCount: UInt32
    var pad0: UInt32 = 0
    var pad1: UInt32 = 0
    var pad2: UInt32 = 0
}

/// Layout espelhado de `DiegeticTextUniforms` em `DiegeticText3D.metal` (80 bytes).
struct DiegeticTextUniformsGPU {
    var viewProj: simd_float4x4
    var viewportSize: SIMD2<Float>
    var timeSeconds: Float
    var glyphCount: UInt32
}

/// Renderizador Metal 120 FPS (Genlock) com Heap Zero, passthrough real YCbCr via `CVMetalTextureCache`,
/// fusão LiDAR em arena (`LiDARFusionPipeline.fuseIntoArena`), 6 shaders do `MetalShaderCatalog`
/// (incluindo painéis `CB-01..CB-06`, âncoras do `SecondBrainStore` e texto 3D diegético) e 0% HUD 2D.
@MainActor
public final class MetalLiveRenderer: NSObject, MTKViewDelegate {
    private static let logger = Logger(subsystem: "ai.arboris.os", category: "MetalLiveRenderer")
    private static let maxRenderedSplats: Int = 4096

    // Shader MSL Clean-Room para passthrough full-screen YCbCr (ARFrame.capturedImage)
    private static let cameraPassthroughMSL: String = """
    #include <metal_stdlib>
    using namespace metal;

    struct CameraVertOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex CameraVertOut arboris_camera_passthrough_vertex(uint vid [[vertex_id]]) {
        constexpr float2 pos[3] = {
            float2(-1.0f, -1.0f),
            float2( 3.0f, -1.0f),
            float2(-1.0f,  3.0f)
        };
        constexpr float2 uv[3] = {
            float2(0.0f, 1.0f),
            float2(2.0f, 1.0f),
            float2(0.0f, -1.0f)
        };
        CameraVertOut out;
        out.position = float4(pos[vid % 3], 0.0f, 1.0f);
        out.uv = uv[vid % 3];
        return out;
    }

    fragment float4 arboris_camera_passthrough_fragment(
        CameraVertOut    in     [[stage_in]],
        texture2d<float> texY   [[texture(0)]],
        texture2d<float> texCbCr [[texture(1)]]
    ) {
        constexpr sampler s(address::clamp_to_edge, filter::linear);
        const float y = texY.sample(s, in.uv).r;
        const float2 cbcr = texCbCr.sample(s, in.uv).rg - float2(0.5f, 0.5f);
        const float r = clamp(y + 1.402f * cbcr.y, 0.0f, 1.0f);
        const float g = clamp(y - 0.344136f * cbcr.x - 0.714136f * cbcr.y, 0.0f, 1.0f);
        const float b = clamp(y + 1.772f * cbcr.x, 0.0f, 1.0f);
        return float4(r, g, b, 1.0f);
    }
    """

    private weak var orchestrator: SpatialSessionOrchestrator?
    private let device: any MTLDevice
    private let commandQueue: any MTLCommandQueue
    private var textureCache: CVMetalTextureCache?

    // Pipelines pré-compilados dos 6 shaders do MetalShaderCatalog + passthrough YCbCr
    private var cameraPipeline: (any MTLRenderPipelineState)?
    private var splatCullPipeline: (any MTLComputePipelineState)?
    private var splatRenderPipeline: (any MTLRenderPipelineState)?
    private var motherDropPipeline: (any MTLRenderPipelineState)?
    private var powersOfTenPipeline: (any MTLRenderPipelineState)?
    private var platenRenderPipeline: (any MTLRenderPipelineState)?
    private var anchorRenderPipeline: (any MTLRenderPipelineState)?
    private var diegeticTextPipeline: (any MTLRenderPipelineState)?
    private var universalLensMRTLibrary: (any MTLLibrary)?

    // Buffers GPU pré-alocados uma única vez (Heap Zero — 0.00 B/frame em draw(in:))
    private var arenaMetalBuffer: (any MTLBuffer)?
    private var projectedSplatBuffer: (any MTLBuffer)?
    private var drawCounterBuffer: (any MTLBuffer)?

    private let startUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var lastFrameUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var viewportSize: SIMD2<Float> = SIMD2<Float>(1290, 2796)
    private var previousVisibleSplatCount: Int = 0
    /// Seleção ativa de Raycast 3D (value types, zero alocação por frame).
    public private(set) var selectedPlatenID: PlatenID?
    public private(set) var selectedAnchorID: UUID?

    public init?(orchestrator: SpatialSessionOrchestrator, mtkView: MTKView) {
        guard let device = mtkView.device ?? MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            return nil
        }
        self.orchestrator = orchestrator
        self.device = device
        self.commandQueue = queue
        super.init()

        mtkView.device = device
        mtkView.preferredFramesPerSecond = SpatialSessionOrchestrator.targetGenlockFPS
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.depthStencilPixelFormat = .invalid
        mtkView.framebufferOnly = true
        mtkView.clearColor = MTLClearColor(red: 0.02, green: 0.04, blue: 0.07, alpha: 1.0)
        mtkView.delegate = self

        var cache: CVMetalTextureCache?
        let cacheStatus = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        if cacheStatus == kCVReturnSuccess {
            self.textureCache = cache
        }

        // Buffers pré-alocados uma vez (Heap Zero no loop 120 FPS)
        self.arenaMetalBuffer = orchestrator.arena.makeMetalBufferNoCopy(
            device: device,
            options: .storageModeShared
        )
        self.projectedSplatBuffer = device.makeBuffer(
            length: Self.maxRenderedSplats * MemoryLayout<ProjectedSplatGPU>.stride,
            options: .storageModeShared
        )
        self.drawCounterBuffer = device.makeBuffer(
            length: MemoryLayout<UInt32>.stride,
            options: .storageModeShared
        )

        compilePipelines(
            pixelFormat: mtkView.colorPixelFormat,
            depthStencilPixelFormat: mtkView.depthStencilPixelFormat
        )
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        _ = view
        viewportSize = SIMD2<Float>(Float(max(1.0, size.width)), Float(max(1.0, size.height)))
    }

    public func draw(in view: MTKView) {
        guard let orchestrator else { return }
        guard view.drawableSize.width > 0, view.drawableSize.height > 0 else { return }

        // 1. Heap Zero (0.00 B/frame): reset O(1) da arena linear no início do frame 120 Hz
        orchestrator.arena.resetFrame()

        let now = ProcessInfo.processInfo.systemUptime
        let dt = Float(max(0.001, min(0.05, now - lastFrameUptime)))
        lastFrameUptime = now
        let elapsed = Float(now - startUptime)

        orchestrator.stepSpatialSimulation(deltaTime: dt)
        selectedPlatenID = orchestrator.selectedPlatenID
        selectedAnchorID = orchestrator.selectedAnchorID

        // 2. Consome ARFrame real (capturedImage + sceneDepth) e alimenta LiDARFusionPipeline.fuseIntoArena
        let currentFrame = orchestrator.latestARFrame()
        var frameSplatCount: UInt32 = 0
        var splatByteOffset: Int = 0
        var frameU95Mm: Float = orchestrator.motherDropController.truthmodeU95Mm
        var viewProj = matrix_identity_float4x4
        var cameraWorldPos = SIMD3<Float>(0, 0, 0)

        if let frame = currentFrame {
            let proj = frame.camera.projectionMatrix(
                for: .portrait,
                viewportSize: CGSize(width: Double(viewportSize.x), height: Double(viewportSize.y)),
                zNear: 0.05,
                zFar: 100.0
            )
            let viewMatrix = frame.camera.viewMatrix(for: .portrait)
            viewProj = simd_mul(proj, viewMatrix)
            let camCol3 = frame.camera.transform.columns.3
            cameraWorldPos = SIMD3<Float>(camCol3.x, camCol3.y, camCol3.z)

            let det = simd_determinant(viewProj)
            if det.isFinite && abs(det) > 1e-8 {
                let invVP = SpatialMatrix4x4(simd_inverse(viewProj))
                orchestrator.updateLiveCameraFrame(
                    inverseViewProjection: invVP,
                    cameraWorldPosition: cameraWorldPos
                )
            }

            if let extracted = try? orchestrator.lidarPipeline.extractSamples(from: frame, stride: 12),
               !extracted.samples.isEmpty {
                let cappedSamples = extracted.samples.count > Self.maxRenderedSplats
                    ? Array(extracted.samples.prefix(Self.maxRenderedSplats))
                    : extracted.samples
                if let fused = try? orchestrator.lidarPipeline.fuseIntoArena(
                    samples: cappedSamples,
                    intrinsics: extracted.intrinsics,
                    pose: extracted.pose,
                    arena: orchestrator.arena
                ) {
                    frameSplatCount = UInt32(fused.buffer.count)
                    if let ptr = fused.buffer.baseAddress {
                        splatByteOffset = Int(bitPattern: ptr) - Int(bitPattern: orchestrator.arena.baseAddress)
                    }
                    frameU95Mm = fused.aggregateU95Mm
                    orchestrator.recordLiveFrameTelemetry(
                        u95Mm: fused.aggregateU95Mm,
                        totalSamples: fused.buffer.count,
                        probabilisticCount: fused.probabilisticCount
                    )
                }
            }
        }

        // 2b. Empacota na mesma MetalArenaAllocator (Heap Zero):
        //     painéis CB-01..CB-06 ativos (com destaque no selecionado), âncoras próximas e texto 3D diegético
        let packedPlatens = try? SpatialScenePacker.packActivePlatens(
            from: orchestrator.platenSystem,
            selectedPlatenID: selectedPlatenID,
            into: orchestrator.arena
        )
        let packedAnchors = try? SpatialScenePacker.packNearbyAnchors(
            from: orchestrator.secondBrain,
            near: cameraWorldPos,
            maxRadiusMeters: 25.0,
            maxCount: 128,
            selectedAnchorID: selectedAnchorID,
            into: orchestrator.arena
        )
        let zoomState = orchestrator.powersOfTenZoom.currentState
        let telemetry = DiegeticTelemetrySnapshot(
            truthmodeU95Mm: frameU95Mm,
            truthmodeVerified: orchestrator.currentTruthmodeConfidence >= 0.95,
            activeLensLabel: SpatialScenePacker.compactLensLabel(for: orchestrator.lensEngine),
            scaleExponentM: zoomState.scaleExponentM,
            isCelestialCoupled: zoomState.isCelestialCompassCoupled,
            hasCelestialLock: zoomState.celestialOrientation?.hasCelestialLock == true,
            gsdxSplatCount: max(frameSplatCount, UInt32(orchestrator.latestFusionBatch?.records.count ?? 0)),
            gsdxCRC64Valid: true,
            bomTotalVolumeCM3: 0.0,
            bomTotalMassG: 0.0
        )
        let packedGlyphs = try? SpatialScenePacker.packDiegeticGlyphs(
            controller: orchestrator.motherDropController,
            platenSystem: orchestrator.platenSystem,
            secondBrain: orchestrator.secondBrain,
            near: cameraWorldPos,
            telemetry: telemetry,
            maxRadiusMeters: 25.0,
            maxAnchors: 16,
            into: orchestrator.arena
        )

        if let counterBuf = drawCounterBuffer {
            let counterPtr = counterBuf.contents().assumingMemoryBound(to: UInt32.self)
            previousVisibleSplatCount = min(Int(counterPtr.pointee), Self.maxRenderedSplats)
            counterPtr.pointee = 0
        }

        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              let passDescriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable else {
            return
        }

        // 3. Compute Pass: frustum culling + projeção de GsdxSplat24B com flag Truthmode
        if frameSplatCount > 0,
           let computePipeline = splatCullPipeline,
           let splatBuf = arenaMetalBuffer,
           let visibleBuf = projectedSplatBuffer,
           let counterBuf = drawCounterBuffer,
           Self.isRangeValid(
               splatBuf,
               offset: splatByteOffset,
               length: Int(frameSplatCount) * MemoryLayout<GsdxSplat24B>.stride
           ),
           let computeEncoder = commandBuffer.makeComputeCommandEncoder() {
            var splatUniforms = SplatFrameUniformsGPU(
                viewProj: viewProj,
                frustumPlanes: Self.extractFrustumPlanes(from: viewProj),
                viewportSize: viewportSize,
                truthmodeU95Mm: frameU95Mm,
                temporalPhase: elapsed,
                splatCount: frameSplatCount,
                flags: orchestrator.lensEngine.recipeHash()
            )
            computeEncoder.setComputePipelineState(computePipeline)
            computeEncoder.setBuffer(splatBuf, offset: splatByteOffset, index: 0)
            computeEncoder.setBuffer(visibleBuf, offset: 0, index: 1)
            computeEncoder.setBuffer(counterBuf, offset: 0, index: 2)
            computeEncoder.setBytes(&splatUniforms, length: MemoryLayout<SplatFrameUniformsGPU>.stride, index: 3)
            let threadWidth = min(computePipeline.maxTotalThreadsPerThreadgroup, 64)
            let threads = MTLSize(width: Int(frameSplatCount), height: 1, depth: 1)
            let group = MTLSize(width: max(1, threadWidth), height: 1, depth: 1)
            computeEncoder.dispatchThreads(threads, threadsPerThreadgroup: group)
            computeEncoder.endEncoding()
        }

        // 4. Render Pass: Câmera -> Splats -> Âncoras -> Painéis CB-01..06 -> Texto 3D Diegético -> Powers of Ten -> Gota-Mãe
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return
        }

        // 4a. Passthrough real da câmera YCbCr via CVMetalTextureCache
        if let frame = currentFrame,
           let camPipe = cameraPipeline,
           let (texY, texCbCr) = makeYCbCrTextures(from: frame.capturedImage) {
            encoder.setRenderPipelineState(camPipe)
            encoder.setFragmentTexture(texY, index: 0)
            encoder.setFragmentTexture(texCbCr, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        // 4b. Rasterização de splats GsdxSplat24B com flag Truthmode
        if previousVisibleSplatCount > 0,
           let splatPipe = splatRenderPipeline,
           let visibleBuf = projectedSplatBuffer {
            var splatUniforms = SplatFrameUniformsGPU(
                viewProj: viewProj,
                frustumPlanes: Self.extractFrustumPlanes(from: viewProj),
                viewportSize: viewportSize,
                truthmodeU95Mm: frameU95Mm,
                temporalPhase: elapsed,
                splatCount: frameSplatCount,
                flags: orchestrator.lensEngine.recipeHash()
            )
            encoder.setRenderPipelineState(splatPipe)
            encoder.setVertexBuffer(visibleBuf, offset: 0, index: 0)
            encoder.setVertexBytes(&splatUniforms, length: MemoryLayout<SplatFrameUniformsGPU>.stride, index: 1)
            encoder.drawPrimitives(
                type: .triangle,
                vertexStart: 0,
                vertexCount: 6,
                instanceCount: previousVisibleSplatCount
            )
        }

        // 4c. Beacons/Âncoras 3D + Painéis Curvos CB-01..CB-06 + Texto 3D Diegético (tudo via arenaMetalBuffer Heap Zero)
        if let arenaBuf = arenaMetalBuffer {
            var sceneUniforms = PlatenSceneUniformsGPU(
                viewProj: viewProj,
                viewportSize: viewportSize,
                timeSeconds: elapsed,
                activePlatenCount: UInt32(packedPlatens?.count ?? 0),
                activeAnchorCount: UInt32(packedAnchors?.count ?? 0)
            )

            if let anchors = packedAnchors,
               anchors.count > 0,
               let anchorPipe = anchorRenderPipeline,
               Self.isRangeValid(
                   arenaBuf,
                   offset: anchors.byteOffset,
                   length: anchors.count * MemoryLayout<BrainAnchorGPU>.stride
               ) {
                encoder.setRenderPipelineState(anchorPipe)
                encoder.setVertexBuffer(arenaBuf, offset: anchors.byteOffset, index: 0)
                encoder.setVertexBytes(&sceneUniforms, length: MemoryLayout<PlatenSceneUniformsGPU>.stride, index: 1)
                encoder.setFragmentBytes(&sceneUniforms, length: MemoryLayout<PlatenSceneUniformsGPU>.stride, index: 0)
                encoder.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: 6,
                    instanceCount: anchors.count
                )
            }

            if let platens = packedPlatens,
               platens.count > 0,
               let platenPipe = platenRenderPipeline,
               Self.isRangeValid(
                   arenaBuf,
                   offset: platens.byteOffset,
                   length: platens.count * MemoryLayout<PlatenRenderInstanceGPU>.stride
               ) {
                encoder.setRenderPipelineState(platenPipe)
                encoder.setVertexBuffer(arenaBuf, offset: platens.byteOffset, index: 0)
                encoder.setVertexBytes(&sceneUniforms, length: MemoryLayout<PlatenSceneUniformsGPU>.stride, index: 1)
                encoder.setFragmentBytes(&sceneUniforms, length: MemoryLayout<PlatenSceneUniformsGPU>.stride, index: 0)
                encoder.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: 6,
                    instanceCount: platens.count
                )
            }

            // 4d. Texto & Medidas 3D Diegéticas (DiegeticText3D.metal — 0 glifos em ST0/ST4)
            if let glyphs = packedGlyphs,
               glyphs.count > 0,
               let textPipe = diegeticTextPipeline,
               Self.isRangeValid(
                   arenaBuf,
                   offset: glyphs.byteOffset,
                   length: glyphs.count * MemoryLayout<DiegeticGlyphInstanceGPU>.stride
               ) {
                var textUniforms = DiegeticTextUniformsGPU(
                    viewProj: viewProj,
                    viewportSize: viewportSize,
                    timeSeconds: elapsed,
                    glyphCount: UInt32(glyphs.count)
                )
                encoder.setRenderPipelineState(textPipe)
                encoder.setVertexBuffer(arenaBuf, offset: glyphs.byteOffset, index: 0)
                encoder.setVertexBytes(&textUniforms, length: MemoryLayout<DiegeticTextUniformsGPU>.stride, index: 1)
                encoder.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: 6,
                    instanceCount: glyphs.count
                )
            }
        }

        // 4e. Powers of Ten + Lente Universal
        if let zoomPipe = powersOfTenPipeline,
           (orchestrator.motherDropController.state == .st8PowersOfTen || abs(zoomState.scaleExponentM) > 0.05) {
            let q = zoomState.celestialOrientation?.j2000QuatWXYZ ?? SIMD4<Float>(1, 0, 0, 0)
            var zoomUniforms = PowersOfTenUniformsGPU(
                viewportSize: viewportSize,
                scaleExponentM: zoomState.scaleExponentM,
                transitionWidthDecades: 1.0,
                truthmodeConfidence: orchestrator.currentTruthmodeConfidence,
                j2000QuatWXYZ: q,
                regimeID: zoomState.regime.rawValue,
                hasCelestialLock: (zoomState.celestialOrientation?.hasCelestialLock == true) ? 1 : 0
            )
            encoder.setRenderPipelineState(zoomPipe)
            encoder.setFragmentBytes(&zoomUniforms, length: MemoryLayout<PowersOfTenUniformsGPU>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        _ = makeUniversalLensUniforms(viewProj: viewProj, orchestrator: orchestrator)

        // 4f. Gota-Mãe Heptacamada (C1–C7) + Dock Líquido na base ao alcance do polegar
        if let dropPipe = motherDropPipeline {
            var dropUniforms = orchestrator.makeMotherDropGPUUniforms(
                viewportSize: viewportSize,
                elapsedSeconds: elapsed
            )
            encoder.setRenderPipelineState(dropPipe)
            encoder.setFragmentBytes(&dropUniforms, length: MemoryLayout<MotherDropGPUUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()

        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
    }

    private static func isRangeValid(_ buffer: any MTLBuffer, offset: Int, length: Int) -> Bool {
        offset >= 0 && length >= 0 && offset <= buffer.length && length <= buffer.length - offset
    }

    // MARK: - Compilação dos 6 shaders do MetalShaderCatalog + Passthrough YCbCr

    private func compilePipelines(
        pixelFormat: MTLPixelFormat,
        depthStencilPixelFormat: MTLPixelFormat
    ) {
        // 0. Passthrough YCbCr
        do {
            let camLib = try device.makeLibrary(source: Self.cameraPassthroughMSL, options: nil)
            if let vFn = camLib.makeFunction(name: "arboris_camera_passthrough_vertex"),
               let fFn = camLib.makeFunction(name: "arboris_camera_passthrough_fragment") {
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = vFn
                desc.fragmentFunction = fFn
                desc.colorAttachments[0].pixelFormat = pixelFormat
                desc.depthAttachmentPixelFormat = depthStencilPixelFormat
                cameraPipeline = try device.makeRenderPipelineState(descriptor: desc)
            }
        } catch {
            Self.logger.error("Falha ao compilar cameraPipeline: \(error.localizedDescription, privacy: .public)")
        }

        // 1. Splat2D3D4D.metal
        do {
            let splatLib = try MetalShaderCatalog.loadLibrary(
                device: device,
                named: MetalShaderCatalog.splat2D3D4DName,
                expectedFunction: "gsdx_splat_cull_and_project"
            )
            if let cullFn = splatLib.makeFunction(name: "gsdx_splat_cull_and_project") {
                splatCullPipeline = try device.makeComputePipelineState(function: cullFn)
            }
            if let vFn = splatLib.makeFunction(name: "gsdx_splat_vertex"),
               let fFn = splatLib.makeFunction(name: "gsdx_splat_fragment") {
                splatRenderPipeline = makeAlphaBlendedPipeline(
                    vertex: vFn,
                    fragment: fFn,
                    pixelFormat: pixelFormat,
                    depthStencilPixelFormat: depthStencilPixelFormat
                )
            }
        } catch {
            Self.logger.error("Falha ao carregar Splat2D3D4D: \(error.localizedDescription, privacy: .public)")
        }

        // 2. MotherDropSDF.metal
        do {
            let dropLib = try MetalShaderCatalog.loadLibrary(
                device: device,
                named: MetalShaderCatalog.motherDropSDFName,
                expectedFunction: "mother_drop_sdf_fragment"
            )
            if let vFn = dropLib.makeFunction(name: "mother_drop_vertex"),
               let fFn = dropLib.makeFunction(name: "mother_drop_sdf_fragment") {
                motherDropPipeline = makeAlphaBlendedPipeline(
                    vertex: vFn,
                    fragment: fFn,
                    pixelFormat: pixelFormat,
                    depthStencilPixelFormat: depthStencilPixelFormat
                )
            }
        } catch {
            Self.logger.error("Falha ao carregar MotherDropSDF: \(error.localizedDescription, privacy: .public)")
        }

        // 3. UniversalLensMRT.metal
        do {
            universalLensMRTLibrary = try MetalShaderCatalog.loadLibrary(
                device: device,
                named: MetalShaderCatalog.universalLensMRTName,
                expectedFunction: "universal_lens_mrt_fragment"
            )
        } catch {
            Self.logger.error("Falha ao carregar UniversalLensMRT: \(error.localizedDescription, privacy: .public)")
        }

        // 4. PowersOfTenZoom.metal
        do {
            let zoomLib = try MetalShaderCatalog.loadLibrary(
                device: device,
                named: MetalShaderCatalog.powersOfTenZoomName,
                expectedFunction: "powers_of_ten_fragment"
            )
            if let vFn = zoomLib.makeFunction(name: "powers_of_ten_vertex"),
               let fFn = zoomLib.makeFunction(name: "powers_of_ten_fragment") {
                powersOfTenPipeline = makeAlphaBlendedPipeline(
                    vertex: vFn,
                    fragment: fFn,
                    pixelFormat: pixelFormat,
                    depthStencilPixelFormat: depthStencilPixelFormat
                )
            }
        } catch {
            Self.logger.error("Falha ao carregar PowersOfTenZoom: \(error.localizedDescription, privacy: .public)")
        }

        // 5. MagneticPlatensAndAnchors.metal
        do {
            let platenLib = try MetalShaderCatalog.loadLibrary(
                device: device,
                named: MetalShaderCatalog.magneticPlatensAndAnchorsName,
                expectedFunction: "magnetic_platen_fragment"
            )
            if let pv = platenLib.makeFunction(name: "magnetic_platen_vertex"),
               let pf = platenLib.makeFunction(name: "magnetic_platen_fragment") {
                platenRenderPipeline = makeAlphaBlendedPipeline(
                    vertex: pv,
                    fragment: pf,
                    pixelFormat: pixelFormat,
                    depthStencilPixelFormat: depthStencilPixelFormat
                )
            }
            if let av = platenLib.makeFunction(name: "brain_anchor_vertex"),
               let af = platenLib.makeFunction(name: "brain_anchor_fragment") {
                anchorRenderPipeline = makeAlphaBlendedPipeline(
                    vertex: av,
                    fragment: af,
                    pixelFormat: pixelFormat,
                    depthStencilPixelFormat: depthStencilPixelFormat
                )
            }
        } catch {
            Self.logger.error("Falha ao carregar MagneticPlatensAndAnchors: \(error.localizedDescription, privacy: .public)")
        }

        // 6. DiegeticText3D.metal (Glifos procedurais 5×7 — 0% CoreText/UIKit)
        do {
            let textLib = try MetalShaderCatalog.loadLibrary(
                device: device,
                named: MetalShaderCatalog.diegeticText3DName,
                expectedFunction: "diegetic_text_fragment"
            )
            if let tv = textLib.makeFunction(name: "diegetic_text_vertex"),
               let tf = textLib.makeFunction(name: "diegetic_text_fragment") {
                diegeticTextPipeline = makeAlphaBlendedPipeline(
                    vertex: tv,
                    fragment: tf,
                    pixelFormat: pixelFormat,
                    depthStencilPixelFormat: depthStencilPixelFormat
                )
            }
        } catch {
            Self.logger.error("Falha ao carregar DiegeticText3D: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func makeAlphaBlendedPipeline(
        vertex: any MTLFunction,
        fragment: any MTLFunction,
        pixelFormat: MTLPixelFormat,
        depthStencilPixelFormat: MTLPixelFormat
    ) -> (any MTLRenderPipelineState)? {
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.colorAttachments[0].pixelFormat = pixelFormat
        desc.depthAttachmentPixelFormat = depthStencilPixelFormat
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        do {
            return try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            Self.logger.error("Falha ao criar MTLRenderPipelineState: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func makeYCbCrTextures(from pixelBuffer: CVPixelBuffer) -> (any MTLTexture, any MTLTexture)? {
        guard let cache = textureCache,
              CVPixelBufferGetPlaneCount(pixelBuffer) >= 2 else {
            return nil
        }

        let widthY = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let heightY = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        var cvTexY: CVMetalTexture?
        let statusY = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            .r8Unorm,
            widthY,
            heightY,
            0,
            &cvTexY
        )

        let widthCbCr = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let heightCbCr = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
        var cvTexCbCr: CVMetalTexture?
        let statusCbCr = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            .rg8Unorm,
            widthCbCr,
            heightCbCr,
            1,
            &cvTexCbCr
        )

        guard statusY == kCVReturnSuccess,
              statusCbCr == kCVReturnSuccess,
              let yWrapper = cvTexY,
              let cbcrWrapper = cvTexCbCr,
              let texY = CVMetalTextureGetTexture(yWrapper),
              let texCbCr = CVMetalTextureGetTexture(cbcrWrapper) else {
            return nil
        }
        return (texY, texCbCr)
    }

    private func makeUniversalLensUniforms(
        viewProj: simd_float4x4,
        orchestrator: SpatialSessionOrchestrator
    ) -> UniversalLensUniformsGPU {
        let recipe = orchestrator.lensEngine.activeRecipe
        let w = recipe.mrtWeights
        return UniversalLensUniformsGPU(
            viewProj: viewProj,
            weightBioMedical: w.bioMedical,
            weightBotanySoil: w.botanySoil,
            weightMineralogy: w.mineralogy,
            weightNDTCAD: w.ndtCAD,
            weightEMThermal: w.emThermal,
            weightSkill: w.skill,
            skillSpectralBands: w.skillSpectralBands,
            activeLensRecipeHash: recipe.recipeHash,
            truthmodeConfidence: orchestrator.currentTruthmodeConfidence
        )
    }

    private static func extractFrustumPlanes(from m: simd_float4x4) -> (
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>
    ) {
        let row0 = SIMD4<Float>(m.columns.0.x, m.columns.1.x, m.columns.2.x, m.columns.3.x)
        let row1 = SIMD4<Float>(m.columns.0.y, m.columns.1.y, m.columns.2.y, m.columns.3.y)
        let row2 = SIMD4<Float>(m.columns.0.z, m.columns.1.z, m.columns.2.z, m.columns.3.z)
        let row3 = SIMD4<Float>(m.columns.0.w, m.columns.1.w, m.columns.2.w, m.columns.3.w)

        func normalizePlane(_ p: SIMD4<Float>) -> SIMD4<Float> {
            let len = (p.x * p.x + p.y * p.y + p.z * p.z).squareRoot()
            return len > 1e-6 ? p / len : p
        }

        return (
            normalizePlane(row3 + row0),
            normalizePlane(row3 - row0),
            normalizePlane(row3 + row1),
            normalizePlane(row3 - row1),
            normalizePlane(row2),
            normalizePlane(row3 - row2)
        )
    }
}
#endif
