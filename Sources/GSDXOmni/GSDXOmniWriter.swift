import Foundation
import GSDXOmniC

public enum GSDXOmniError: Error, Equatable, Sendable {
    case invalidMagic
    case unsupportedVersion(UInt32)
    case truncatedFile
    case checksumMismatch(expected: UInt64, actual: UInt64)
    case ioFailure(String)
}

public struct GSDXOmniWriter: Sendable {
    public init() {}

    private static func align64(_ value: Int) -> Int {
        (value + 63) & ~63
    }

    public func write(
        to url: URL,
        splats: [GsdxSplat24B],
        parametricItems: [GsdxParametricItem64B] = [],
        truthmodeU95mm: Float = 0.5,
        shannonEntropyBits: Float = 0.99,
        scaleExponentM: Float = 0.0
    ) throws {
        let headerSize = MemoryLayout<GsdxHeaderV10Omni>.stride
        let splatsOffset = headerSize
        let splatsBytes = splats.count * MemoryLayout<GsdxSplat24B>.stride
        let parametricOffset = Self.align64(splatsOffset + splatsBytes)
        let parametricBytes = parametricItems.count * MemoryLayout<GsdxParametricItem64B>.stride
        let totalSize = Self.align64(parametricOffset + parametricBytes)

        var data = Data(count: totalSize)
        var header = GsdxHeaderV10Omni()
        header.magic = GSDX_MAGIC_V10
        header.version = GSDX_VERSION_V10
        header.flags = GSDX_BLK_VOLUMETRIC_24B.rawValue
            | (parametricItems.isEmpty ? 0 : GSDX_BLK_PARAMETRIC_BOM.rawValue)
        header.splat_count = UInt32(splats.count)
        header.parametric_count = UInt32(parametricItems.count)
        header.timestamp_ns = DispatchTime.now().uptimeNanoseconds
        header.truthmode_u95_mm = truthmodeU95mm
        header.shannon_entropy_bits = shannonEntropyBits
        header.offset_splats_24b = UInt64(splatsOffset)
        header.offset_parametric_bom = parametricItems.isEmpty ? 0 : UInt64(parametricOffset)
        header.total_file_bytes = UInt64(totalSize)
        header.scale_exponent_m = scaleExponentM
        header.zone_anchor_xyz_vac = (0.0, 0.0, 1.45, 1.9)
        header.j2000_quat_wxyz = (1.0, 0.0, 0.0, 0.0)
        header.world_transform_mat4 = (
            1, 0, 0, 0,
            0, 1, 0, 0,
            0, 0, 1, 0,
            0, 0, 0, 1
        )

        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }

            if !splats.isEmpty {
                splats.withUnsafeBytes { src in
                    if let srcBase = src.baseAddress {
                        _ = memcpy(base.advanced(by: splatsOffset), srcBase, splatsBytes)
                    }
                }
            }
            if !parametricItems.isEmpty {
                parametricItems.withUnsafeBytes { src in
                    if let srcBase = src.baseAddress {
                        _ = memcpy(base.advanced(by: parametricOffset), srcBase, parametricBytes)
                    }
                }
            }

            // Calcula CRC-64/XZ sobre todo o payload após o header (0x100 até o fim)
            let payloadPtr = UnsafeRawBufferPointer(
                start: base.advanced(by: headerSize),
                count: totalSize - headerSize
            )
            header.crc64_xz = CRC64XZ.compute(payloadPtr)

            withUnsafeBytes(of: &header) { hdrBytes in
                if let hdrBase = hdrBytes.baseAddress {
                    _ = memcpy(base, hdrBase, headerSize)
                }
            }
        }

        try data.write(to: url, options: .atomic)
    }
}
