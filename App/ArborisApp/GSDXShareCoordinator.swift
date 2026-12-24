#if canImport(UIKit)
import Foundation
import UIKit
import GSDXOmni

/// Coordenador de exportação e compartilhamento nativo de `.GSDX v10-OMNI` + BOM `.csv`.
/// Acionado exclusivamente por intenção espacial (`CB-06` / Gota-Mãe / Voz) — 0% botões 2D na `Viewport3D`.
@MainActor
public final class GSDXShareCoordinator {
    private let reader: GSDXOmniReader
    private let bomExporter: GSDXBOMExporter

    public init(
        reader: GSDXOmniReader = GSDXOmniReader(),
        bomExporter: GSDXBOMExporter = GSDXBOMExporter()
    ) {
        self.reader = reader
        self.bomExporter = bomExporter
    }

    /// Valida o arquivo `.GSDX v10-OMNI` via `GSDXOmniReader` (`mmap` + `CRC-64/XZ`) antes de exportar
    /// e grava o arquivo `.csv` de BOM ao lado do `.gsdx`. Rejeita arquivos corrompidos.
    public func prepareVerifiedExportPackage(for gsdxURL: URL) throws -> (gsdxURL: URL, bomCSVURL: URL) {
        let verifiedDocument = try reader.read(from: gsdxURL)
        let csvContent = bomExporter.exportBOMCSV(from: verifiedDocument)

        let baseName = gsdxURL.deletingPathExtension().lastPathComponent
        let bomCSVURL = gsdxURL
            .deletingLastPathComponent()
            .appendingPathComponent("\(baseName)_BOM.csv")
        try Data(csvContent.utf8).write(to: bomCSVURL, options: .atomic)
        return (gsdxURL, bomCSVURL)
    }

    /// Valida integridade `CRC-64/XZ`, gera BOM `.csv` e apresenta o `UIActivityViewController` nativo.
    @discardableResult
    public func presentNativeShareSheet(
        for gsdxURL: URL,
        from presenter: UIViewController? = nil
    ) throws -> (gsdxURL: URL, bomCSVURL: URL) {
        let package = try prepareVerifiedExportPackage(for: gsdxURL)
        guard let hostController = presenter ?? activeRootViewController() else {
            return package
        }

        let activityController = UIActivityViewController(
            activityItems: [package.gsdxURL, package.bomCSVURL],
            applicationActivities: nil
        )
        if let popover = activityController.popoverPresentationController {
            popover.sourceView = hostController.view
            let bounds = hostController.view.bounds
            popover.sourceRect = CGRect(
                x: bounds.midX,
                y: bounds.maxY * 0.85,
                width: 1,
                height: 1
            )
        }
        hostController.present(activityController, animated: true)
        return package
    }

    private func activeRootViewController() -> UIViewController? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?
            .keyWindow?
            .rootViewController
    }
}
#endif
