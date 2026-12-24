import Foundation
import GSDXOmniC

public struct GSDXOmniDocument: Sendable {
    public let header: GsdxHeaderV10Omni
    public let splats: [GsdxSplat24B]
    public let parametricItems: [GsdxParametricItem64B]

    public var totalVolumeCm3: Float {
        parametricItems.reduce(0) { $0 + $1.volume_cm3 }
    }

    public var totalEstimatedMassG: Float {
        parametricItems.reduce(0) { $0 + $1.estimated_mass_g }
    }
}

public struct GSDXOmniReader: Sendable {
    public init() {}

    public func read(from url: URL) throws -> GSDXOmniDocument {
        // Mapeamento Zero-Copy via POSIX mmap (.alwaysMapped)
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let headerSize = MemoryLayout<GsdxHeaderV10Omni>.stride
        guard data.count >= headerSize else { throw GSDXOmniError.truncatedFile }

        return try data.withUnsafeBytes { raw in
            let header = raw.load(as: GsdxHeaderV10Omni.self)
            guard header.magic == GSDX_MAGIC_V10 else { throw GSDXOmniError.invalidMagic }
            guard header.version == GSDX_VERSION_V10 else {
                throw GSDXOmniError.unsupportedVersion(header.version)
            }
            guard data.count >= Int(header.total_file_bytes) else {
                throw GSDXOmniError.truncatedFile
            }

            let payloadPtr = UnsafeRawBufferPointer(
                start: raw.baseAddress!.advanced(by: headerSize),
                count: Int(header.total_file_bytes) - headerSize
            )
            let actualCRC = CRC64XZ.compute(payloadPtr)
            guard actualCRC == header.crc64_xz else {
                throw GSDXOmniError.checksumMismatch(expected: header.crc64_xz, actual: actualCRC)
            }

            var splats: [GsdxSplat24B] = []
            if header.splat_count > 0 {
                let offset = Int(header.offset_splats_24b)
                let count = Int(header.splat_count)
                let ptr = raw.baseAddress!.advanced(by: offset).assumingMemoryBound(to: GsdxSplat24B.self)
                splats = Array(UnsafeBufferPointer(start: ptr, count: count))
            }

            var items: [GsdxParametricItem64B] = []
            if header.parametric_count > 0 && header.offset_parametric_bom > 0 {
                let offset = Int(header.offset_parametric_bom)
                let count = Int(header.parametric_count)
                let ptr = raw.baseAddress!.advanced(by: offset).assumingMemoryBound(to: GsdxParametricItem64B.self)
                items = Array(UnsafeBufferPointer(start: ptr, count: count))
            }

            return GSDXOmniDocument(header: header, splats: splats, parametricItems: items)
        }
    }
}
