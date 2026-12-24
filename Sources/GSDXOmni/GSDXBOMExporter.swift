import Foundation
import GSDXOmniC

/// Item estruturado de Lista de Materiais (BOM) derivado de `GsdxParametricItem64B`.
public struct GSDXBOMReportItem: Codable, Sendable, Equatable {
    public let primitiveID: UInt32
    public let primitiveType: UInt16
    public let materialCode: UInt16
    public let flags: UInt32
    public let dimXMM: Float
    public let dimYMM: Float
    public let dimZMM: Float
    public let volumeCM3: Float
    public let estimatedMassG: Float
    public let toleranceMM: Float

    public init(from raw: GsdxParametricItem64B) {
        self.primitiveID = raw.primitive_id
        self.primitiveType = raw.primitive_type
        self.materialCode = raw.material_code
        self.flags = raw.flags
        self.dimXMM = raw.dimensions_mm.0
        self.dimYMM = raw.dimensions_mm.1
        self.dimZMM = raw.dimensions_mm.2
        self.volumeCM3 = raw.volume_cm3
        self.estimatedMassG = raw.estimated_mass_g
        self.toleranceMM = raw.tolerance_mm
    }
}

/// Relatório auditado de BOM + integridade `.GSDX v10-OMNI` (`CRC-64/XZ` e `U95`).
public struct GSDXBOMReport: Codable, Sendable, Equatable {
    public let formatVersion: String
    public let splatCount: UInt32
    public let parametricCount: UInt32
    public let truthmodeU95MM: Float
    public let crc64XZHex: String
    public let totalVolumeCM3: Float
    public let totalEstimatedMassG: Float
    public let items: [GSDXBOMReportItem]
}

/// Exportador determinístico de Lista de Materiais (BOM) em JSON e CSV a partir de um
/// `GSDXOmniDocument` previamente validado por `GSDXOmniReader` + `CRC-64/XZ`.
public struct GSDXBOMExporter: Sendable {
    public init() {}

    /// Constrói o relatório estruturado de BOM e metadados de integridade do documento.
    public func buildReport(from document: GSDXOmniDocument) -> GSDXBOMReport {
        GSDXBOMReport(
            formatVersion: "GSDX-v10-OMNI",
            splatCount: document.header.splat_count,
            parametricCount: document.header.parametric_count,
            truthmodeU95MM: document.header.truthmode_u95_mm,
            crc64XZHex: Self.formatCRC64Hex(document.header.crc64_xz),
            totalVolumeCM3: document.totalVolumeCm3,
            totalEstimatedMassG: document.totalEstimatedMassG,
            items: document.parametricItems.map(GSDXBOMReportItem.init(from:))
        )
    }

    /// Serializa o relatório de BOM em JSON determinístico (chaves ordenadas).
    public func exportBOMJSON(from document: GSDXOmniDocument) throws -> Data {
        let report = buildReport(from: document)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(report)
    }

    /// Serializa o relatório de BOM em CSV determinístico com cabeçalho de integridade `.GSDX v10-OMNI`.
    public func exportBOMCSV(from document: GSDXOmniDocument) -> String {
        let report = buildReport(from: document)
        var lines: [String] = [
            "# format=\(report.formatVersion),splat_count=\(report.splatCount),truthmode_u95_mm=\(Self.formatFloat(report.truthmodeU95MM)),crc64_xz=\(report.crc64XZHex),total_volume_cm3=\(Self.formatFloat(report.totalVolumeCM3)),total_estimated_mass_g=\(Self.formatFloat(report.totalEstimatedMassG))",
            "primitive_id,primitive_type,material_code,flags,dim_x_mm,dim_y_mm,dim_z_mm,volume_cm3,estimated_mass_g,tolerance_mm"
        ]
        for item in report.items {
            lines.append(
                [
                    String(item.primitiveID),
                    String(item.primitiveType),
                    String(item.materialCode),
                    String(item.flags),
                    Self.formatFloat(item.dimXMM),
                    Self.formatFloat(item.dimYMM),
                    Self.formatFloat(item.dimZMM),
                    Self.formatFloat(item.volumeCM3),
                    Self.formatFloat(item.estimatedMassG),
                    Self.formatFloat(item.toleranceMM)
                ].joined(separator: ",")
            )
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Formata um `UInt64` como hexadecimal fixo de 16 dígitos (`0x0000000000000000`).
    public static func formatCRC64Hex(_ value: UInt64) -> String {
        let raw = String(value, radix: 16, uppercase: true)
        let padding = String(repeating: "0", count: max(0, 16 - raw.count))
        return "0x" + padding + raw
    }

    private static func formatFloat(_ value: Float) -> String {
        String(format: "%.3f", Double(value))
    }
}
