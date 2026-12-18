import Foundation
import GSDXOmni
import GSDXOmniC
#if os(iOS) && canImport(ARKit) && canImport(CoreVideo)
import ARKit
import CoreVideo
#endif

/// Erros explícitos do pipeline de fusão métrica LiDAR Truthmode.
public enum LiDARFusionError: Error, Equatable, Sendable {
    case invalidIntrinsics
    case invalidDepth(Float)
    case invalidConfidence(Float)
    case emptyBatch
}

/// Parâmetros intrínsecos de câmera pinhole (em pixels).
public struct CameraIntrinsics: Sendable, Equatable {
    public let fx: Float
    public let fy: Float
    public let cx: Float
    public let cy: Float

    public init(fx: Float, fy: Float, cx: Float, cy: Float) throws {
        guard fx > 0, fy > 0, fx.isFinite, fy.isFinite, cx.isFinite, cy.isFinite else {
            throw LiDARFusionError.invalidIntrinsics
        }
        self.fx = fx
        self.fy = fy
        self.cx = cx
        self.cy = cy
    }
}

/// Pose VIO métrica da câmera no referencial de mundo (translação em metros + quatérnio unitário WXYZ).
public struct VIOPose: Sendable, Equatable {
    public let positionMeters: SIMD3<Float>
    public let rotationQuatWXYZ: SIMD4<Float>
    /// Incerteza padrão da estimativa de pose VIO (em mm).
    public let poseSigmaMm: Float

    public static let identity = VIOPose(
        positionMeters: SIMD3<Float>(0, 0, 0),
        rotationQuatWXYZ: SIMD4<Float>(1, 0, 0, 0),
        poseSigmaMm: 0.35
    )

    public init(
        positionMeters: SIMD3<Float>,
        rotationQuatWXYZ: SIMD4<Float>,
        poseSigmaMm: Float = 0.35
    ) {
        self.positionMeters = positionMeters
        let norm = (rotationQuatWXYZ.x * rotationQuatWXYZ.x
            + rotationQuatWXYZ.y * rotationQuatWXYZ.y
            + rotationQuatWXYZ.z * rotationQuatWXYZ.z
            + rotationQuatWXYZ.w * rotationQuatWXYZ.w).squareRoot()
        if norm > 1e-6 {
            self.rotationQuatWXYZ = rotationQuatWXYZ / norm
        } else {
            self.rotationQuatWXYZ = SIMD4<Float>(1, 0, 0, 0)
        }
        self.poseSigmaMm = max(0, poseSigmaMm)
    }

    /// Aplica rotação pelo quatérnio WXYZ e translação métrica ao ponto no espaço de câmera.
    public func transformPoint(_ localPoint: SIMD3<Float>) -> SIMD3<Float> {
        let w = rotationQuatWXYZ.x
        let qv = SIMD3<Float>(rotationQuatWXYZ.y, rotationQuatWXYZ.z, rotationQuatWXYZ.w)
        let uv = cross(qv, localPoint)
        let uuv = cross(qv, uv)
        let rotated = localPoint + 2.0 * (w * uv + uuv)
        return rotated + positionMeters
    }

    private func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(
            a.y * b.z - a.z * b.y,
            a.z * b.x - a.x * b.z,
            a.x * b.y - a.y * b.x
        )
    }
}

/// Amostra métrica de profundidade (`sceneDepth`) com confiança estocástica.
public struct DepthSample: Sendable, Equatable {
    public let pixelX: Float
    public let pixelY: Float
    public let depthMeters: Float
    public let confidence: Float
    public let sensorSigmaMm: Float?
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8
    public let a: UInt8

    public init(
        pixelX: Float,
        pixelY: Float,
        depthMeters: Float,
        confidence: Float,
        sensorSigmaMm: Float? = nil,
        r: UInt8 = 220,
        g: UInt8 = 230,
        b: UInt8 = 240,
        a: UInt8 = 255
    ) {
        self.pixelX = pixelX
        self.pixelY = pixelY
        self.depthMeters = depthMeters
        self.confidence = confidence
        self.sensorSigmaMm = sensorSigmaMm
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }
}

/// Resultado de fusão por amostra com rastreabilidade GUM (`U95` em mm) e estado Truthmode.
public struct FusedSplatRecord: Sendable {
    public let splat: GsdxSplat24B
    public let confidence: Float
    public let u95Mm: Float
    /// Obrigatório em Truthmode: `true` sempre que `confidence < 0.95` (proibido forjar geometria determinística).
    public let probabilisticEnvelope: Bool
}

/// Lote consolidado de fusão LiDAR pronto para GPU ou exportação `.GSDX v10-OMNI`.
public struct LiDARFusionBatch: Sendable {
    public let records: [FusedSplatRecord]
    public let aggregateU95Mm: Float
    public let deterministicCount: Int
    public let probabilisticCount: Int

    public var splats: [GsdxSplat24B] {
        records.map(\.splat)
    }

    public var hasProbabilisticEnvelope: Bool {
        probabilisticCount > 0
    }
}

/// Pipeline de fusão de profundidade métrica (`sceneDepth` + pose VIO) para `GsdxSplat24B`
/// sob protocolo estrito **Truthmode** (incerteza expandida GUM `U95`, limiar de confiança 0.95).
public struct LiDARFusionPipeline: Sendable {
    /// Limiar canônico Truthmode: amostras abaixo de 0.95 ativam obrigatoriamente `probabilisticEnvelope`.
    public static let deterministicConfidenceThreshold: Float = 0.95
    /// Fator de abrangência GUM (JCGM 100:2008) para nível de confiança de 95%.
    public static let gumCoverageFactor95: Float = 1.96
    /// Bit de sinal IEEE-754 fp16 reservado em `scale_fp16.0` para propagar o flag Truthmode sem alterar os 24 B.
    public static let probabilisticFlagMaskFP16: UInt16 = 0x8000

    public init() {}

    /// Converte uma única amostra de profundidade (`sceneDepth`) + pose VIO em um `GsdxSplat24B` auditado.
    public func fuseSample(
        _ sample: DepthSample,
        intrinsics: CameraIntrinsics,
        pose: VIOPose
    ) throws -> FusedSplatRecord {
        guard sample.depthMeters > 0, sample.depthMeters.isFinite else {
            throw LiDARFusionError.invalidDepth(sample.depthMeters)
        }
        guard sample.confidence >= 0, sample.confidence <= 1, sample.confidence.isFinite else {
            throw LiDARFusionError.invalidConfidence(sample.confidence)
        }

        // Back-projection métrica no frame da câmera (em metros)
        let xCam = (sample.pixelX - intrinsics.cx) * sample.depthMeters / intrinsics.fx
        let yCam = (sample.pixelY - intrinsics.cy) * sample.depthMeters / intrinsics.fy
        let zCam = sample.depthMeters
        let worldPos = pose.transformPoint(SIMD3<Float>(xCam, yCam, zCam))

        // Cálculo de incerteza combinada GUM (u_c = sqrt(u_depth^2 + u_vio^2)) e U95 = k * u_c (mm)
        let baseSensorSigmaMm = max(0.05, sample.sensorSigmaMm ?? (0.25 + 0.15 * sample.depthMeters))
        let isProbabilistic = sample.confidence < Self.deterministicConfidenceThreshold
        let stochasticFactor: Float = isProbabilistic
            ? (1.0 / max(sample.confidence, 0.10))
            : 1.0
        let effectiveDepthSigmaMm = baseSensorSigmaMm * stochasticFactor
        let combinedSigmaMm = (effectiveDepthSigmaMm * effectiveDepthSigmaMm
            + pose.poseSigmaMm * pose.poseSigmaMm).squareRoot()
        let u95Mm = Self.gumCoverageFactor95 * combinedSigmaMm

        // Raio espacial do splat em metros (expandido ao envelope U95 quando probabilístico)
        let pixelFootprintM = sample.depthMeters / min(intrinsics.fx, intrinsics.fy)
        let radiusM = isProbabilistic
            ? max(pixelFootprintM, u95Mm * 0.001)
            : max(pixelFootprintM, 0.0005)
        let halfRadius = Self.float32ToFloat16Bits(radiusM)
        let encodedScaleX: UInt16 = isProbabilistic
            ? (halfRadius | Self.probabilisticFlagMaskFP16)
            : (halfRadius & ~Self.probabilisticFlagMaskFP16)

        var splat = GsdxSplat24B()
        splat.pos_xyz = (worldPos.x, worldPos.y, worldPos.z)
        splat.scale_fp16 = (encodedScaleX, halfRadius, halfRadius)
        // Normal canônica voltada à câmera em codificação octaédrica uint8 (128, 128)
        splat.rot_oct = (128, 128)
        let effectiveAlpha: UInt8 = isProbabilistic
            ? UInt8(max(32, min(200, Int(Float(sample.a) * max(sample.confidence, 0.25)))))
            : sample.a
        splat.rgba_sh0 = (sample.r, sample.g, sample.b, effectiveAlpha)

        return FusedSplatRecord(
            splat: splat,
            confidence: sample.confidence,
            u95Mm: u95Mm,
            probabilisticEnvelope: isProbabilistic
        )
    }

    /// Funde um lote de amostras `sceneDepth` sob pose VIO retornando estatísticas Truthmode GUM.
    public func fuse(
        samples: [DepthSample],
        intrinsics: CameraIntrinsics,
        pose: VIOPose
    ) throws -> LiDARFusionBatch {
        guard !samples.isEmpty else {
            throw LiDARFusionError.emptyBatch
        }

        var records: [FusedSplatRecord] = []
        records.reserveCapacity(samples.count)
        var sumSqU95: Double = 0
        var deterministicCount = 0
        var probabilisticCount = 0

        for sample in samples {
            let record = try fuseSample(sample, intrinsics: intrinsics, pose: pose)
            records.append(record)
            let u = Double(record.u95Mm)
            sumSqU95 += u * u
            if record.probabilisticEnvelope {
                probabilisticCount += 1
            } else {
                deterministicCount += 1
            }
        }

        let rmsU95Mm = Float((sumSqU95 / Double(records.count)).squareRoot())
        return LiDARFusionBatch(
            records: records,
            aggregateU95Mm: rmsU95Mm,
            deterministicCount: deterministicCount,
            probabilisticCount: probabilisticCount
        )
    }

    /// Funde amostras diretamente para dentro de uma `MetalArenaAllocator` (Heap Zero por frame).
    public func fuseIntoArena(
        samples: [DepthSample],
        intrinsics: CameraIntrinsics,
        pose: VIOPose,
        arena: MetalArenaAllocator
    ) throws -> (buffer: UnsafeMutableBufferPointer<GsdxSplat24B>, aggregateU95Mm: Float, probabilisticCount: Int) {
        guard !samples.isEmpty else {
            throw LiDARFusionError.emptyBatch
        }
        let dst = try arena.allocate(count: samples.count, as: GsdxSplat24B.self)
        var sumSqU95: Double = 0
        var probabilisticCount = 0

        for (index, sample) in samples.enumerated() {
            let record = try fuseSample(sample, intrinsics: intrinsics, pose: pose)
            dst[index] = record.splat
            let u = Double(record.u95Mm)
            sumSqU95 += u * u
            if record.probabilisticEnvelope {
                probabilisticCount += 1
            }
        }

        let rmsU95Mm = Float((sumSqU95 / Double(samples.count)).squareRoot())
        return (dst, rmsU95Mm, probabilisticCount)
    }

    /// Exporta diretamente os splats fundidos para o container binário `.GSDX v10-OMNI` com `CRC-64/XZ`.
    public func exportToGSDX(
        batch: LiDARFusionBatch,
        to url: URL,
        parametricItems: [GsdxParametricItem64B] = [],
        shannonEntropyBits: Float = 0.99,
        scaleExponentM: Float = 0.0,
        writer: GSDXOmniWriter = GSDXOmniWriter()
    ) throws {
        try writer.write(
            to: url,
            splats: batch.splats,
            parametricItems: parametricItems,
            truthmodeU95mm: batch.aggregateU95Mm,
            shannonEntropyBits: shannonEntropyBits,
            scaleExponentM: scaleExponentM
        )
    }

    /// Verifica se um `GsdxSplat24B` carrega a marcação Truthmode de envelope probabilístico.
    public static func isProbabilisticEnvelope(_ splat: GsdxSplat24B) -> Bool {
        (splat.scale_fp16.0 & probabilisticFlagMaskFP16) != 0
    }

    /// Codificador Clean-Room IEEE-754 binary32 -> binary16 (portável Linux x86_64 + Apple Silicon arm64).
    public static func float32ToFloat16Bits(_ value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exponent = Int((bits >> 23) & 0xFF) - 127 + 15
        let mantissa = bits & 0x007F_FFFF

        if exponent <= 0 {
            if exponent < -10 {
                return sign
            }
            let shifted = (mantissa | 0x0080_0000) >> UInt32(1 - exponent)
            return sign | UInt16((shifted + 0x0000_1000) >> 13)
        } else if exponent >= 31 {
            if exponent == 143 && mantissa != 0 {
                return sign | 0x7E00 // NaN
            }
            return sign | 0x7C00 // Inf / clamp
        }
        return sign | UInt16(exponent << 10) | UInt16((mantissa + 0x0000_1000) >> 13)
    }
}

#if os(iOS) && canImport(ARKit) && canImport(CoreVideo)
extension LiDARFusionPipeline {
    /// Extrai amostras reais de um `ARFrame` com `sceneDepth` (iPhone/iPad Pro LiDAR).
    public func extractSamples(from frame: ARFrame, stride step: Int = 4) throws -> (
        samples: [DepthSample],
        intrinsics: CameraIntrinsics,
        pose: VIOPose
    ) {
        guard let depthData = frame.sceneDepth else {
            throw LiDARFusionError.emptyBatch
        }
        let depthMap = depthData.depthMap
        guard CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32 else {
            throw LiDARFusionError.emptyBatch
        }

        let depthLockStatus = CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        guard depthLockStatus == kCVReturnSuccess else {
            throw LiDARFusionError.emptyBatch
        }
        defer { _ = CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }

        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        let depthBytesPerRow = CVPixelBufferGetBytesPerRow(depthMap)
        guard width > 0,
              height > 0,
              depthBytesPerRow >= width * MemoryLayout<Float32>.stride,
              let depthBase = CVPixelBufferGetBaseAddress(depthMap) else {
            throw LiDARFusionError.emptyBatch
        }

        var lockedConfidenceMap: CVPixelBuffer?
        if let candidateConf = depthData.confidenceMap,
           CVPixelBufferGetWidth(candidateConf) >= width,
           CVPixelBufferGetHeight(candidateConf) >= height,
           CVPixelBufferGetBytesPerRow(candidateConf) >= width * MemoryLayout<UInt8>.stride,
           CVPixelBufferLockBaseAddress(candidateConf, .readOnly) == kCVReturnSuccess {
            lockedConfidenceMap = candidateConf
        }
        defer {
            if let lockedConfidenceMap {
                _ = CVPixelBufferUnlockBaseAddress(lockedConfidenceMap, .readOnly)
            }
        }

        let confBase = lockedConfidenceMap.flatMap { CVPixelBufferGetBaseAddress($0) }
        let confBytesPerRow = lockedConfidenceMap.map { CVPixelBufferGetBytesPerRow($0) } ?? 0

        let k = frame.camera.intrinsics
        let imgRes = frame.camera.imageResolution
        let scaleX = Float(width) / Float(max(1.0, imgRes.width))
        let scaleY = Float(height) / Float(max(1.0, imgRes.height))
        let intrinsics = try CameraIntrinsics(
            fx: k.columns.0.x * scaleX,
            fy: k.columns.1.y * scaleY,
            cx: k.columns.2.x * scaleX,
            cy: k.columns.2.y * scaleY
        )

        let t = frame.camera.transform
        let pose = VIOPose(
            positionMeters: SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z),
            rotationQuatWXYZ: Self.quaternionWXYZ(from: t)
        )

        let safeStep = max(1, step)
        var samples: [DepthSample] = []
        samples.reserveCapacity((width / safeStep) * (height / safeStep))

        for y in stride(from: 0, to: height, by: safeStep) {
            let depthRow = depthBase.advanced(by: y * depthBytesPerRow).assumingMemoryBound(to: Float32.self)
            let confRow = confBase?.advanced(by: y * confBytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: 0, to: width, by: safeStep) {
                let d = depthRow[x]
                guard d > 0.05 && d.isFinite else { continue }
                let confLevel: UInt8 = confRow?[x] ?? 1
                // Mapeamento ARConfidenceLevel: 0 (.low) -> 0.40, 1 (.medium) -> 0.80, 2 (.high) -> 0.98
                let confidence: Float = switch confLevel {
                case 2: 0.98
                case 1: 0.80
                default: 0.40
                }
                samples.append(DepthSample(
                    pixelX: Float(x),
                    pixelY: Float(y),
                    depthMeters: d,
                    confidence: confidence
                ))
            }
        }

        return (samples, intrinsics, pose)
    }

    private static func quaternionWXYZ(from m: simd_float4x4) -> SIMD4<Float> {
        let trace = m.columns.0.x + m.columns.1.y + m.columns.2.z
        if trace > 0 {
            let s = (trace + 1.0).squareRoot() * 2.0
            return SIMD4<Float>(
                0.25 * s,
                (m.columns.1.z - m.columns.2.y) / s,
                (m.columns.2.x - m.columns.0.z) / s,
                (m.columns.0.y - m.columns.1.x) / s
            )
        } else if m.columns.0.x > m.columns.1.y && m.columns.0.x > m.columns.2.z {
            let s = (1.0 + m.columns.0.x - m.columns.1.y - m.columns.2.z).squareRoot() * 2.0
            return SIMD4<Float>(
                (m.columns.1.z - m.columns.2.y) / s,
                0.25 * s,
                (m.columns.1.x + m.columns.0.y) / s,
                (m.columns.2.x + m.columns.0.z) / s
            )
        } else if m.columns.1.y > m.columns.2.z {
            let s = (1.0 + m.columns.1.y - m.columns.0.x - m.columns.2.z).squareRoot() * 2.0
            return SIMD4<Float>(
                (m.columns.2.x - m.columns.0.z) / s,
                (m.columns.1.x + m.columns.0.y) / s,
                0.25 * s,
                (m.columns.2.y + m.columns.1.z) / s
            )
        } else {
            let s = (1.0 + m.columns.2.z - m.columns.0.x - m.columns.1.y).squareRoot() * 2.0
            return SIMD4<Float>(
                (m.columns.0.y - m.columns.1.x) / s,
                (m.columns.2.x + m.columns.0.z) / s,
                (m.columns.2.y + m.columns.1.z) / s,
                0.25 * s
            )
        }
    }
}
#endif
