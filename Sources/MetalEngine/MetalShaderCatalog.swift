import Foundation
#if canImport(Metal)
import Metal
#endif

/// Catálogo de shaders MSL empacotados no bundle de recursos do módulo `MetalEngine`.
public enum MetalShaderCatalog: Sendable {
    public static let splat2D3D4DName = "Splat2D3D4D"
    public static let motherDropSDFName = "MotherDropSDF"
    public static let universalLensMRTName = "UniversalLensMRT"
    public static let powersOfTenZoomName = "PowersOfTenZoom"
    public static let magneticPlatensAndAnchorsName = "MagneticPlatensAndAnchors"
    public static let diegeticText3DName = "DiegeticText3D"

    public static var requiredShaderNames: [String] {
        [
            splat2D3D4DName,
            motherDropSDFName,
            universalLensMRTName,
            powersOfTenZoomName,
            magneticPlatensAndAnchorsName,
            diegeticText3DName
        ]
    }

    /// Retorna a URL do arquivo `.metal` dentro de `Bundle.module/Shaders`.
    public static func shaderURL(named name: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: "metal", subdirectory: "Shaders")
    }

    /// Lê o código-fonte MSL de um shader empacotado.
    public static func shaderSource(named name: String) throws -> String {
        guard let url = shaderURL(named: name) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    #if canImport(Metal)
    /// Compila uma `MTLLibrary` diretamente do código-fonte MSL empacotado em dispositivo Apple.
    public static func makeLibrary(device: any MTLDevice, named name: String) throws -> any MTLLibrary {
        let source = try shaderSource(named: name)
        return try device.makeLibrary(source: source, options: nil)
    }
    #endif
}
