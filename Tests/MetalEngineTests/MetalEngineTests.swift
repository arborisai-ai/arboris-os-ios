import Foundation
import Testing
import GSDXOmni
import GSDXOmniC
import MetalEngine

@Suite("MetalEngine — Heap Zero, LiDAR Truthmode & Shaders Suite")
struct MetalEngineTests {

    @Test("Arena Heap Zero: alinhamento 64 B, reset O(1) sem realocação e overflow explícito")
    func arenaHeapZeroAlignmentResetAndOverflow() throws {
        let arena = try MetalArenaAllocator(capacityBytes: 256)
        let originalBase = Int(bitPattern: arena.baseAddress)
        #expect(originalBase % 64 == 0)
        #expect(arena.capacityBytes == 256)
        #expect(arena.usedBytes == 0)

        // Alocação heterogênea (24 B) seguida de outra alocação deve manter ambas alinhadas a 64 B
        let p1 = try arena.allocate(byteCount: 24)
        let p2 = try arena.allocate(byteCount: 13)
        let p3 = try arena.allocate(byteCount: 64)

        #expect(Int(bitPattern: p1) == originalBase)
        #expect(Int(bitPattern: p1) % 64 == 0)
        #expect(Int(bitPattern: p2) % 64 == 0)
        #expect(Int(bitPattern: p3) % 64 == 0)
        #expect(Int(bitPattern: p2) - Int(bitPattern: p1) == 64)
        #expect(Int(bitPattern: p3) - Int(bitPattern: p2) == 64)
        #expect(arena.usedBytes == 192)

        // Overflow explícito sem realocar o ponteiro base
        #expect(throws: MetalArenaError.overflow(requested: 128, available: 64)) {
            _ = try arena.allocate(byteCount: 128)
        }
        #expect(Int(bitPattern: arena.baseAddress) == originalBase)
        #expect(arena.usedBytes == 192)

        // resetFrame() zera o offset em O(1) e reutiliza exatamente o mesmo ponteiro base (0.00 B/frame)
        arena.resetFrame()
        #expect(arena.usedBytes == 0)
        let pAfterReset = try arena.allocate(byteCount: 64)
        #expect(Int(bitPattern: pAfterReset) == originalBase)
        #expect(Int(bitPattern: arena.baseAddress) == originalBase)
    }

    @Test("Truthmode LiDAR: confiança < 0.95 exige probabilisticEnvelope; >= 0.95 é determinístico")
    func lidarTruthmodeProbabilisticEnvelopeRule() throws {
        let pipeline = LiDARFusionPipeline()
        let intrinsics = try CameraIntrinsics(fx: 1000.0, fy: 1000.0, cx: 500.0, cy: 500.0)
        let pose = VIOPose.identity

        let lowConfidenceSample = DepthSample(
            pixelX: 500.0,
            pixelY: 500.0,
            depthMeters: 2.0,
            confidence: 0.82,
            r: 200, g: 160, b: 100, a: 255
        )
        let boundaryLowSample = DepthSample(
            pixelX: 510.0,
            pixelY: 500.0,
            depthMeters: 1.5,
            confidence: 0.949
        )
        let deterministicSample = DepthSample(
            pixelX: 600.0,
            pixelY: 500.0,
            depthMeters: 2.0,
            confidence: 0.98,
            r: 255, g: 240, b: 220, a: 255
        )

        let lowRec = try pipeline.fuseSample(lowConfidenceSample, intrinsics: intrinsics, pose: pose)
        let boundaryRec = try pipeline.fuseSample(boundaryLowSample, intrinsics: intrinsics, pose: pose)
        let detRec = try pipeline.fuseSample(deterministicSample, intrinsics: intrinsics, pose: pose)

        #expect(lowRec.probabilisticEnvelope == true)
        #expect(LiDARFusionPipeline.isProbabilisticEnvelope(lowRec.splat) == true)
        #expect(lowRec.u95Mm > detRec.u95Mm)

        #expect(boundaryRec.probabilisticEnvelope == true)
        #expect(LiDARFusionPipeline.isProbabilisticEnvelope(boundaryRec.splat) == true)

        #expect(detRec.probabilisticEnvelope == false)
        #expect(LiDARFusionPipeline.isProbabilisticEnvelope(detRec.splat) == false)
        #expect(abs(detRec.splat.pos_xyz.0 - 0.2) < 1e-4)
        #expect(abs(detRec.splat.pos_xyz.1 - 0.0) < 1e-4)
        #expect(abs(detRec.splat.pos_xyz.2 - 2.0) < 1e-4)
        #expect(detRec.u95Mm > 0.0)
    }

    @Test("Integração fim-a-fim: LiDARFusionPipeline -> GSDXOmniWriter -> GSDXOmniReader (U95 + CRC-64/XZ)")
    func lidarFusionEndToEndGSDXRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("lidar_sprint2_\(UUID().uuidString).gsdx")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let pipeline = LiDARFusionPipeline()
        let intrinsics = try CameraIntrinsics(fx: 1200.0, fy: 1200.0, cx: 640.0, cy: 360.0)
        let pose = VIOPose(
            positionMeters: SIMD3<Float>(0.5, 1.2, 0.0),
            rotationQuatWXYZ: SIMD4<Float>(1.0, 0.0, 0.0, 0.0),
            poseSigmaMm: 0.40
        )

        let samples: [DepthSample] = [
            DepthSample(pixelX: 640, pixelY: 360, depthMeters: 1.5, confidence: 0.99, r: 240, g: 245, b: 250, a: 255),
            DepthSample(pixelX: 760, pixelY: 360, depthMeters: 1.5, confidence: 0.96, r: 180, g: 210, b: 230, a: 255),
            DepthSample(pixelX: 640, pixelY: 480, depthMeters: 2.4, confidence: 0.78, r: 120, g: 140, b: 160, a: 255)
        ]

        // Também valida fusão Heap Zero na arena
        let arena = try MetalArenaAllocator(capacityBytes: 4096)
        let arenaResult = try pipeline.fuseIntoArena(
            samples: samples,
            intrinsics: intrinsics,
            pose: pose,
            arena: arena
        )
        #expect(arenaResult.buffer.count == 3)
        #expect(arenaResult.probabilisticCount == 1)

        // Fusão + exportação direta para .GSDX v10-OMNI
        let batch = try pipeline.fuse(samples: samples, intrinsics: intrinsics, pose: pose)
        #expect(batch.deterministicCount == 2)
        #expect(batch.probabilisticCount == 1)
        #expect(batch.hasProbabilisticEnvelope == true)

        try pipeline.exportToGSDX(batch: batch, to: tmp)
        let doc = try GSDXOmniReader().read(from: tmp)

        #expect(doc.splats.count == 3)
        #expect(doc.header.splat_count == 3)
        #expect(abs(doc.header.truthmode_u95_mm - batch.aggregateU95Mm) < 1e-4)
        #expect(doc.header.truthmode_u95_mm > 0.0)
        #expect(doc.header.crc64_xz != 0)
        #expect(LiDARFusionPipeline.isProbabilisticEnvelope(doc.splats[0]) == false)
        #expect(LiDARFusionPipeline.isProbabilisticEnvelope(doc.splats[2]) == true)

        // Confirma preservação da integridade CRC-64/XZ em bit-flip após exportação LiDAR
        var corrupted = try Data(contentsOf: tmp)
        corrupted[264] ^= 0x01
        try corrupted.write(to: tmp, options: .atomic)
        #expect(throws: GSDXOmniError.self) {
            _ = try GSDXOmniReader().read(from: tmp)
        }
    }

    @Test("Presença e integridade dos shaders .metal no bundle de recursos")
    func bundledMetalShadersArePresent() throws {
        for name in MetalShaderCatalog.requiredShaderNames {
            let url = MetalShaderCatalog.shaderURL(named: name)
            #expect(url != nil, "Shader \(name).metal ausente no Bundle.module")
            let source = try MetalShaderCatalog.shaderSource(named: name)
            #expect(!source.isEmpty)
        }

        let splatSrc = try MetalShaderCatalog.shaderSource(named: MetalShaderCatalog.splat2D3D4DName)
        #expect(splatSrc.contains("gsdx_splat_cull_and_project"))
        #expect(splatSrc.contains("probabilisticEnvelope"))
        #expect(splatSrc.contains("static_assert(sizeof(GsdxSplat24BGPU) == 24"))

        let dropSrc = try MetalShaderCatalog.shaderSource(named: MetalShaderCatalog.motherDropSDFName)
        #expect(dropSrc.contains("mother_drop_sdf_fragment"))
        #expect(dropSrc.contains("smin_poly"))
        #expect(dropSrc.contains("volumetric_smin"))
    }
}
