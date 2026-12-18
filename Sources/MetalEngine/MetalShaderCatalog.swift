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

    /// Retorna a URL do arquivo `.metal` dentro de `Bundle.module/Shaders` (com fallback para `Bundle.main`).
    public static func shaderURL(named name: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: "metal", subdirectory: "Shaders")
            ?? Bundle.main.url(forResource: name, withExtension: "metal", subdirectory: "Shaders")
            ?? Bundle.main.url(forResource: name, withExtension: "metal")
    }

    /// Lê o código-fonte MSL de um shader empacotado.
    public static func shaderSource(named name: String) throws -> String {
        guard let url = shaderURL(named: name) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    #if canImport(Metal)
    /// Carrega uma `MTLLibrary` em ordem segura:
    /// 1. `device.makeDefaultLibrary(bundle: .module)` (se presente e contiver a função esperada)
    /// 2. `device.makeDefaultLibrary()` (`Bundle.main/default.metallib`, compilado no app)
    /// 3. Fallback: compilação runtime a partir do `.metal` empacotado.
    public static func loadLibrary(
        device: any MTLDevice,
        named name: String,
        expectedFunction: String? = nil
    ) throws -> any MTLLibrary {
        func matchesExpected(_ lib: any MTLLibrary) -> Bool {
            guard let expectedFunction else { return true }
            return lib.makeFunction(name: expectedFunction) != nil
        }

        if let moduleLib = try? device.makeDefaultLibrary(bundle: .module),
           matchesExpected(moduleLib) {
            return moduleLib
        }
        if let mainLib = device.makeDefaultLibrary(),
           matchesExpected(mainLib) {
            return mainLib
        }
        let source = try shaderSource(named: name)
        return try device.makeLibrary(source: source, options: nil)
    }

    /// Compila/carrega uma `MTLLibrary` para o shader informado com fallback seguro.
    public static func makeLibrary(device: any MTLDevice, named name: String) throws -> any MTLLibrary {
        try loadLibrary(device: device, named: name, expectedFunction: nil)
    }
    #endif
}
