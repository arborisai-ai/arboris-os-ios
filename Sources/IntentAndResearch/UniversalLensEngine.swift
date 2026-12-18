import Foundation
import GSDXOmni
import GSDXOmniC

/// Capacidades espectrais/físicas contidas na Lente Universal única do Arboris AI OS.
public enum UniversalLensCapability: Hashable, Sendable, Equatable {
    /// LN-01: Bio-Médica / Fisiológica
    case bioMedical
    /// LN-02: Botânica, Solo e Biomassa
    case botanySoil
    /// LN-03: Mineralogia e Petrografia
    case mineralogy
    /// LN-04: NDT / CAD / Integridade Estrutural
    case ndtCAD
    /// LN-05: Eletromagnética e Térmica
    case emThermal
    /// Lente de domínio `SKILL` sintetizada dinamicamente em runtime
    case skill(id: String)

    /// Identificador canônico estável usado na ordenação e no hash FNV-1a 32-bit.
    public var canonicalID: String {
        switch self {
        case .bioMedical: return "LN-01:bioMedical"
        case .botanySoil: return "LN-02:botanySoil"
        case .mineralogy: return "LN-03:mineralogy"
        case .ndtCAD: return "LN-04:ndtCAD"
        case .emThermal: return "LN-05:emThermal"
        case .skill(let id): return "SKILL:\(id)"
        }
    }
}

/// Definição de uma lente `SKILL` sintetizada em runtime para domínios especializados.
public struct SkillLensDefinition: Hashable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let domain: String
    /// Bandas espectrais em nanômetros ou pesos espectrais finitos e positivos.
    public let spectralBands: [Float]

    public var capability: UniversalLensCapability {
        .skill(id: id)
    }
}

/// Erros explícitos do motor da Lente Universal.
public enum UniversalLensError: Error, Equatable, Sendable {
    case emptyBlendWeights
    case invalidWeight(Float)
    case nonPositiveTotalWeight
    case invalidSkillSpecification(String)
    case unknownSkillLens(String)
}

/// Pesos de MRT (Multi-Render Target) prontos para envio ao `UniversalLensMRT.metal`.
public struct UniversalLensMRTWeights: Sendable, Equatable {
    public let bioMedical: Float
    public let botanySoil: Float
    public let mineralogy: Float
    public let ndtCAD: Float
    public let emThermal: Float
    public let skill: Float
    public let skillSpectralBands: SIMD4<Float>

    public var totalWeight: Float {
        bioMedical + botanySoil + mineralogy + ndtCAD + emThermal + skill
    }
}

/// Receita normalizada (soma dos pesos == 1.0) e determinística da Lente Universal.
public struct UniversalLensRecipe: Sendable, Equatable {
    public let normalizedWeights: [UniversalLensCapability: Float]
    public let mrtWeights: UniversalLensMRTWeights
    public let recipeHash: UInt32

    public var weightSum: Float {
        normalizedWeights.values.reduce(0, +)
    }
}

/// Motor da **Lente Universal única** do Arboris AI OS.
/// Permite alternância imediata (`select`), mesclagem normalizada (`blend`),
/// síntese de lentes `SKILL` em runtime e hash determinístico FNV-1a 32-bit para `.GSDX v10-OMNI`.
public struct UniversalLensEngine: Sendable, Equatable {
    private static let fnv1aOffsetBasis32: UInt32 = 0x811C_9DC5
    private static let fnv1aPrime32: UInt32 = 0x0100_0193

    public private(set) var activeRecipe: UniversalLensRecipe
    public private(set) var registeredSkills: [String: SkillLensDefinition]

    public init(initialLens: UniversalLensCapability = .ndtCAD) {
        self.registeredSkills = [:]
        let initialWeights: [UniversalLensCapability: Float] = [initialLens: 1.0]
        self.activeRecipe = Self.buildNormalizedRecipe(
            from: initialWeights,
            registeredSkills: [:]
        )
    }

    /// Alternância imediata para uma única capacidade da Lente Universal (peso == 1.0).
    @discardableResult
    public mutating func select(lens: UniversalLensCapability) throws -> UniversalLensRecipe {
        if case .skill(let id) = lens, registeredSkills[id] == nil {
            throw UniversalLensError.unknownSkillLens(id)
        }
        activeRecipe = Self.buildNormalizedRecipe(
            from: [lens: 1.0],
            registeredSkills: registeredSkills
        )
        return activeRecipe
    }

    /// Mesclagem normalizada de múltiplas lentes simultâneas (ex.: Botânica + Solo + Térmica).
    /// Garante soma dos pesos == 1.0 sem re-amostragem de geometria no shader MRT.
    @discardableResult
    public mutating func blend(weights: [UniversalLensCapability: Float]) throws -> UniversalLensRecipe {
        guard !weights.isEmpty else {
            throw UniversalLensError.emptyBlendWeights
        }

        var positiveWeights: [UniversalLensCapability: Float] = [:]
        var total: Double = 0.0

        for (capability, weight) in weights {
            guard weight.isFinite && weight >= 0.0 else {
                throw UniversalLensError.invalidWeight(weight)
            }
            if case .skill(let id) = capability, registeredSkills[id] == nil {
                throw UniversalLensError.unknownSkillLens(id)
            }
            if weight > 0.0 {
                positiveWeights[capability] = weight
                total += Double(weight)
            }
        }

        guard total > 0.0 && !positiveWeights.isEmpty else {
            throw UniversalLensError.nonPositiveTotalWeight
        }

        var normalized: [UniversalLensCapability: Float] = [:]
        normalized.reserveCapacity(positiveWeights.count)
        let sortedCaps = positiveWeights.keys.sorted { $0.canonicalID < $1.canonicalID }
        var runningSum: Float = 0.0

        for (idx, cap) in sortedCaps.enumerated() {
            if idx == sortedCaps.count - 1 {
                normalized[cap] = max(0.0, 1.0 - runningSum)
            } else {
                let w = Float(Double(positiveWeights[cap] ?? 0) / total)
                normalized[cap] = w
                runningSum += w
            }
        }

        activeRecipe = Self.buildNormalizedRecipe(
            from: normalized,
            registeredSkills: registeredSkills
        )
        return activeRecipe
    }

    /// Sintetiza e registra em runtime uma nova lente `SKILL` com bandas espectrais próprias.
    @discardableResult
    public mutating func synthesizeSkillLens(
        name: String,
        domain: String,
        spectralBands: [Float]
    ) throws -> SkillLensDefinition {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw UniversalLensError.invalidSkillSpecification("Nome da lente SKILL vazio")
        }
        guard !trimmedDomain.isEmpty else {
            throw UniversalLensError.invalidSkillSpecification("Domínio da lente SKILL vazio")
        }
        guard !spectralBands.isEmpty, spectralBands.allSatisfy({ $0.isFinite && $0 > 0.0 }) else {
            throw UniversalLensError.invalidSkillSpecification("Bandas espectrais devem ser finitas e positivas")
        }

        let slug = Self.canonicalSlug("\(trimmedDomain).\(trimmedName)")
        let definition = SkillLensDefinition(
            id: slug,
            name: trimmedName,
            domain: trimmedDomain,
            spectralBands: spectralBands
        )
        registeredSkills[slug] = definition
        return definition
    }

    /// Hash determinístico FNV-1a 32-bit da receita ativa, gravável diretamente em
    /// `GsdxHeaderV10Omni.active_lens_recipe_hash`.
    public func recipeHash() -> UInt32 {
        activeRecipe.recipeHash
    }

    /// Grava o hash determinístico da receita ativa diretamente no header `.GSDX v10-OMNI`.
    public func applyToHeader(_ header: inout GsdxHeaderV10Omni) {
        header.active_lens_recipe_hash = activeRecipe.recipeHash
    }

    // MARK: - Helpers internos determinísticos

    private static func buildNormalizedRecipe(
        from normalizedWeights: [UniversalLensCapability: Float],
        registeredSkills: [String: SkillLensDefinition]
    ) -> UniversalLensRecipe {
        var bio: Float = 0
        var botany: Float = 0
        var mineral: Float = 0
        var ndt: Float = 0
        var em: Float = 0
        var skillWeight: Float = 0
        var activeSkillBands: [Float] = []

        let sortedCaps = normalizedWeights.keys.sorted { $0.canonicalID < $1.canonicalID }
        for cap in sortedCaps {
            let w = normalizedWeights[cap] ?? 0
            switch cap {
            case .bioMedical: bio += w
            case .botanySoil: botany += w
            case .mineralogy: mineral += w
            case .ndtCAD: ndt += w
            case .emThermal: em += w
            case .skill(let id):
                skillWeight += w
                if let def = registeredSkills[id], activeSkillBands.isEmpty {
                    activeSkillBands = def.spectralBands
                }
            }
        }

        let packedBands = packSpectralBands4(activeSkillBands)
        let mrt = UniversalLensMRTWeights(
            bioMedical: bio,
            botanySoil: botany,
            mineralogy: mineral,
            ndtCAD: ndt,
            emThermal: em,
            skill: skillWeight,
            skillSpectralBands: packedBands
        )
        let hash = computeFNV1a32(
            sortedCaps: sortedCaps,
            weights: normalizedWeights,
            registeredSkills: registeredSkills
        )
        return UniversalLensRecipe(
            normalizedWeights: normalizedWeights,
            mrtWeights: mrt,
            recipeHash: hash
        )
    }

    private static func packSpectralBands4(_ bands: [Float]) -> SIMD4<Float> {
        guard !bands.isEmpty else { return SIMD4<Float>(0, 0, 0, 0) }
        let maxBand = max(bands.max() ?? 1.0, 1e-4)
        func norm(_ index: Int) -> Float {
            guard index < bands.count else { return 0.0 }
            return bands[index] / maxBand
        }
        return SIMD4<Float>(norm(0), norm(1), norm(2), norm(3))
    }

    private static func computeFNV1a32(
        sortedCaps: [UniversalLensCapability],
        weights: [UniversalLensCapability: Float],
        registeredSkills: [String: SkillLensDefinition]
    ) -> UInt32 {
        var hash = fnv1aOffsetBasis32
        func feed(_ string: String) {
            for byte in string.utf8 {
                hash ^= UInt32(byte)
                hash &*= fnv1aPrime32
            }
        }
        func feedUInt32(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { bytes in
                for byte in bytes {
                    hash ^= UInt32(byte)
                    hash &*= fnv1aPrime32
                }
            }
        }

        for cap in sortedCaps {
            feed(cap.canonicalID)
            feed("=")
            // Quantização determinística em 1e-4 para estabilidade numérica entre plataformas
            let quantized = UInt32((Double(weights[cap] ?? 0.0) * 10_000.0).rounded())
            feedUInt32(quantized)
            if case .skill(let id) = cap, let def = registeredSkills[id] {
                feed("|")
                feed(def.domain)
                for band in def.spectralBands {
                    feedUInt32(UInt32((Double(band) * 100.0).rounded()))
                }
            }
            feed(";")
        }
        return hash
    }

    private static func canonicalSlug(_ raw: String) -> String {
        let lower = raw.lowercased()
        var out = ""
        out.reserveCapacity(lower.count)
        var lastWasDash = false
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "." {
                out.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash {
                out.append("-")
                lastWasDash = true
            }
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
    }
}
