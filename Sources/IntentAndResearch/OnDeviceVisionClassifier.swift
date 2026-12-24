import Foundation

/// Domínio de lente recomendado para classificação visual on-device (alinhado à Lente Universal).
public typealias UniversalLensDomain = UniversalLensCapability

extension SpatialMemoryNode {
    /// Alias canônico de categoria de memória espacial para interoperabilidade com classificadores visuais.
    public typealias Category = SpatialMemoryCategory
}

/// Resultado de classificação visual on-device (Neural Engine, 100% offline) auditado sob `#TRUTHMODE`.
public struct VisualClassificationResult: Sendable, Equatable {
    public let rawIdentifier: String
    public let mappedCategory: SpatialMemoryNode.Category
    public let confidence: Float
    /// Obrigatório em `#TRUTHMODE`: `true` somente quando `confidence >= 0.70`.
    /// Se `false`, é proibido gravar rótulo definitivo automaticamente no `SecondBrainStore`.
    public let truthmodeVerified: Bool
    public let recommendedLens: UniversalLensDomain

    public init(
        rawIdentifier: String,
        mappedCategory: SpatialMemoryNode.Category,
        confidence: Float,
        recommendedLens: UniversalLensDomain
    ) {
        let clamped = confidence.isFinite ? min(1.0, max(0.0, confidence)) : 0.0
        self.rawIdentifier = rawIdentifier
        self.mappedCategory = mappedCategory
        self.confidence = clamped
        self.truthmodeVerified = clamped >= RuleBasedVisualMapper.truthmodeConfidenceThreshold
        self.recommendedLens = recommendedLens
    }
}

/// Contrato `Sendable` para provedores de classificação visual on-device.
public protocol VisualClassificationProvider: Sendable {
    func classify(rawIdentifier: String, confidence: Float) -> VisualClassificationResult
}

/// Mapeador determinístico Clean-Room de identificadores taxonômicos crus do `Vision`
/// (`VNClassifyImageRequest`) para `SpatialMemoryNode.Category` + lente da Lente Universal,
/// aplicando corte estrito `#TRUTHMODE` (`confidence >= 0.70`).
public struct RuleBasedVisualMapper: VisualClassificationProvider, Sendable {
    /// Corte mínimo `#TRUTHMODE` para aceitação de classificação visual on-device.
    public static let truthmodeConfidenceThreshold: Float = 0.70

    private static let plantKeywords: [String] = [
        "plant", "tree", "leaf", "leaves", "foliage", "flower", "flora", "fern",
        "pine", "conifer", "araucaria", "grass", "moss", "forest", "shrub", "bush",
        "branch", "bark", "botan", "herb", "seedling", "cactus", "succulent",
        "planta", "folha", "arvore", "árvore", "flor", "floresta", "grama"
    ]

    private static let animalKeywords: [String] = [
        "dog", "cat", "bird", "canine", "feline", "avian", "mammal", "insect",
        "reptile", "amphibian", "fish", "wildlife", "animal", "horse", "cow",
        "sheep", "deer", "fox", "owl", "eagle", "parrot", "bee", "butterfly",
        "spider", "pet", "puppy", "kitten", "cao", "cão", "gato", "ave", "passaro", "pássaro"
    ]

    private static let soilKeywords: [String] = [
        "soil", "dirt", "mud", "sand", "clay", "rock", "stone", "mineral",
        "crystal", "quartz", "granite", "basalt", "ore", "pebble", "gravel",
        "sediment", "geolog", "earth", "loam", "silt", "solo", "rocha", "pedra", "terra", "areia"
    ]

    private static let structureKeywords: [String] = [
        "engine", "motor", "machine", "machinery", "tool", "wrench", "hammer",
        "drill", "screwdriver", "beam", "girder", "bridge", "wall", "building",
        "architecture", "concrete", "steel", "pipe", "gear", "turbine", "truss",
        "pillar", "column", "scaffold", "structure", "construction", "roof",
        "ferramenta", "estrutura", "viga", "parede", "tubo", "obra", "concreto"
    ]

    public init() {}

    /// Mapeia um identificador bruto e confiança para categoria espacial + lente recomendada sob `#TRUTHMODE`.
    public func classify(rawIdentifier: String, confidence: Float) -> VisualClassificationResult {
        let normalized = rawIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")

        let (category, lens) = mapCategoryAndLens(for: normalized)
        return VisualClassificationResult(
            rawIdentifier: rawIdentifier,
            mappedCategory: category,
            confidence: confidence,
            recommendedLens: lens
        )
    }

    /// Garante a regra `#TRUTHMODE`: nunca persiste rótulo definitivo automaticamente quando confiança < 0.70.
    public func canAutoPersistDefinitiveLabel(for result: VisualClassificationResult) -> Bool {
        result.truthmodeVerified
    }

    private func mapCategoryAndLens(for normalized: String) -> (SpatialMemoryNode.Category, UniversalLensDomain) {
        if Self.matchesAny(normalized, keywords: Self.plantKeywords) {
            return (.plant, .botanySoil)
        }
        if Self.matchesAny(normalized, keywords: Self.animalKeywords) {
            return (.animal, .botanySoil)
        }
        if Self.matchesAny(normalized, keywords: Self.soilKeywords) {
            return (.soil, .mineralogy)
        }
        if Self.matchesAny(normalized, keywords: Self.structureKeywords) {
            return (.structure, .ndtCAD)
        }
        return (.object, .ndtCAD)
    }

    private static func matchesAny(_ text: String, keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }
}
