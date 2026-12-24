import Foundation
import SpatialUI
import MetalEngine

/// Modalidades de entrada fundidas automaticamente pelo `IntentRouter`.
public enum InputModality: Hashable, Sendable, Equatable {
    case visionLiDAR
    case voice
    case thumb
    case quickPrompt
}

/// Sinal perceptual de Visão/LiDAR (distância, objeto focado, anomalia e confiança).
public struct VisionSignal: Sendable, Equatable {
    public let distanceMeters: Float?
    public let focusedObjectLabel: String?
    public let confidence: Float
    public let hasStructuralAnomaly: Bool

    public init(
        distanceMeters: Float? = nil,
        focusedObjectLabel: String? = nil,
        confidence: Float = 0.96,
        hasStructuralAnomaly: Bool = false
    ) {
        self.distanceMeters = distanceMeters
        self.focusedObjectLabel = focusedObjectLabel
        self.confidence = min(1.0, max(0.0, confidence))
        self.hasStructuralAnomaly = hasStructuralAnomaly
    }
}

/// Sinal de Voz natural (transcrição e confiança ASR).
public struct VoiceSignal: Sendable, Equatable {
    public let transcript: String
    public let confidence: Float

    public init(transcript: String, confidence: Float = 0.96) {
        self.transcript = transcript
        self.confidence = min(1.0, max(0.0, confidence))
    }
}

/// Sinal cinético do Polegar derivado diretamente da `MotherDropController` (ST0–ST8).
public struct ThumbSignal: Sendable, Equatable {
    public let motherDropState: MotherDropState
    public let activeThumbIntent: SpatialIntent
    public let scaleExponentM: Float

    public init(
        motherDropState: MotherDropState,
        activeThumbIntent: SpatialIntent = .none,
        scaleExponentM: Float = 0.0
    ) {
        self.motherDropState = motherDropState
        self.activeThumbIntent = activeThumbIntent
        self.scaleExponentM = scaleExponentM
    }

    public init(controller: MotherDropController) {
        self.motherDropState = controller.state
        self.activeThumbIntent = controller.activeIntent
        self.scaleExponentM = controller.scaleExponentM
    }
}

/// Sinal de Prompt Rápido contextual.
public struct QuickPromptSignal: Sendable, Equatable {
    public let text: String
    public let confidence: Float

    public init(text: String, confidence: Float = 0.98) {
        self.text = text
        self.confidence = min(1.0, max(0.0, confidence))
    }
}

/// Intenções concretas classificadas pelo motor de fusão multimodal.
public enum RoutedIntentKind: String, CaseIterable, Sendable, Equatable {
    case research
    case identify
    case build
    case diagnose
    case zoomPowersOfTen
    case celestialObserve
    case idle
}

/// Ação recomendada para a Lente Universal (`UniversalLensEngine` / `PowersOfTenZoom`).
public enum LensRecommendation: Sendable, Equatable {
    case none
    case select(UniversalLensCapability)
    case blend([UniversalLensCapability: Float])
    case setPowersOfTen(targetExponentM: Float)
    case coupleCelestialCompass(targetExponentM: Float)
}

/// Resultado consolidado da fusão multimodal pronto para dirigir `MagneticPlatenSystem` e `UniversalLensEngine`.
public struct ResolvedIntent: Sendable, Equatable {
    public let kind: RoutedIntentKind
    /// Confiança normalizada no intervalo `[0.0, 1.0]`.
    public let confidence: Float
    /// Intenção espacial correspondente para materialização seletiva de `CB-01..CB-06`.
    public let spatialIntent: SpatialIntent
    /// Ação recomendada para a Lente Universal / Zoom Infinito.
    public let lensRecommendation: LensRecommendation
    /// Modalidades que contribuíram para a decisão.
    public let contributingModalities: Set<InputModality>
    /// Truthmode: `true` quando uma intenção ativa possui confiança normalizada < 0.95.
    public let probabilisticEnvelope: Bool
}

/// Motor de Intenções Multimodal que funde até 4 sinais simultâneos
/// (Visão/LiDAR, Voz, Polegar ST0–ST8 e Prompt Rápido) sem nenhum HUD 2D.
public struct IntentRouter: Sendable {
    public static let deterministicConfidenceThreshold: Float = 0.95

    public init() {}

    /// Funde os sinais disponíveis e retorna o `ResolvedIntent` determinístico.
    public func route(
        vision: VisionSignal? = nil,
        voice: VoiceSignal? = nil,
        thumb: ThumbSignal? = nil,
        quickPrompt: QuickPromptSignal? = nil
    ) -> ResolvedIntent {
        var scores: [RoutedIntentKind: Float] = [
            .research: 0,
            .identify: 0,
            .build: 0,
            .diagnose: 0,
            .zoomPowersOfTen: 0,
            .celestialObserve: 0
        ]
        var modalities: Set<InputModality> = []
        var modalityConfidences: [Float] = []
        var inferredTargetExponent: Float? = nil
        var inferredLensHint: UniversalLensCapability? = nil

        // 1. Sinal de Polegar (FSM ST0–ST8 da Gota-Mãe)
        if let thumb {
            switch thumb.motherDropState {
            case .st0Quiescent, .st4ZenSilence:
                break
            case .st1FovealMeniscus, .st2RadialMenu:
                modalities.insert(.thumb)
                modalityConfidences.append(0.95)
            case .st3MetrologyCompass:
                modalities.insert(.thumb)
                modalityConfidences.append(0.97)
                scores[.diagnose, default: 0] += 0.55
                scores[.build, default: 0] += 0.25
            case .st5SecondBrain:
                modalities.insert(.thumb)
                modalityConfidences.append(0.97)
                scores[.research, default: 0] += 0.85
            case .st6ActiveCapsule:
                modalities.insert(.thumb)
                modalityConfidences.append(0.97)
                switch thumb.activeThumbIntent {
                case .construction:
                    scores[.build, default: 0] += 0.90
                case .research, .secondBrain:
                    scores[.research, default: 0] += 0.85
                case .capture, .metrology:
                    scores[.diagnose, default: 0] += 0.80
                case .powersOfTen:
                    scores[.zoomPowersOfTen, default: 0] += 0.85
                case .none:
                    break
                }
            case .st7UltraScan:
                modalities.insert(.thumb)
                modalityConfidences.append(0.98)
                scores[.diagnose, default: 0] += 0.65
                scores[.build, default: 0] += 0.45
            case .st8PowersOfTen:
                modalities.insert(.thumb)
                modalityConfidences.append(0.98)
                inferredTargetExponent = thumb.scaleExponentM
                if thumb.scaleExponentM >= PowersOfTenZoom.celestialCouplingThresholdM {
                    scores[.celestialObserve, default: 0] += 0.95
                } else {
                    scores[.zoomPowersOfTen, default: 0] += 0.95
                }
            }
        }

        // 2. Sinal de Visão / LiDAR
        if let vision {
            let label = vision.focusedObjectLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let hasVisionCue = !label.isEmpty || vision.hasStructuralAnomaly || vision.distanceMeters != nil
            if hasVisionCue {
                modalities.insert(.visionLiDAR)
                modalityConfidences.append(vision.confidence)

                if vision.hasStructuralAnomaly {
                    scores[.diagnose, default: 0] += 0.90 * vision.confidence
                    inferredLensHint = .ndtCAD
                }

                if !label.isEmpty {
                    let lower = label.lowercased()
                    if Self.containsAny(lower, keywords: ["planta", "folha", "solo", "arvore", "árvore", "botan", "plant", "leaf", "soil"]) {
                        scores[.identify, default: 0] += 0.70 * vision.confidence
                        inferredLensHint = .botanySoil
                    } else if Self.containsAny(lower, keywords: ["rocha", "mineral", "cristal", "quartzo", "rock", "mineral", "ore"]) {
                        scores[.identify, default: 0] += 0.70 * vision.confidence
                        inferredLensHint = .mineralogy
                    } else if Self.containsAny(lower, keywords: ["pele", "pulso", "bio", "tecido", "skin", "tissue"]) {
                        scores[.diagnose, default: 0] += 0.70 * vision.confidence
                        inferredLensHint = .bioMedical
                    } else if Self.containsAny(lower, keywords: ["viga", "parede", "peca", "peça", "motor", "tubo", "beam", "wall", "pipe", "cad"]) {
                        scores[.build, default: 0] += 0.55 * vision.confidence
                        scores[.diagnose, default: 0] += 0.40 * vision.confidence
                        inferredLensHint = .ndtCAD
                    } else if Self.containsAny(lower, keywords: ["ceu", "céu", "estrela", "lua", "planeta", "sky", "star", "moon", "planet"]) {
                        scores[.celestialObserve, default: 0] += 0.85 * vision.confidence
                    } else {
                        scores[.identify, default: 0] += 0.50 * vision.confidence
                    }
                }

                if let dist = vision.distanceMeters, dist > 0 && dist < 3.0 {
                    scores[.build, default: 0] += 0.20 * vision.confidence
                    scores[.diagnose, default: 0] += 0.15 * vision.confidence
                }
            }
        }

        // 3. Sinal de Voz
        if let voice {
            let cleaned = voice.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                modalities.insert(.voice)
                modalityConfidences.append(voice.confidence)
                Self.accumulateTextScores(
                    cleaned,
                    weight: 1.0 * voice.confidence,
                    scores: &scores,
                    lensHint: &inferredLensHint,
                    targetExponent: &inferredTargetExponent
                )
            }
        }

        // 4. Sinal de Prompt Rápido
        if let quickPrompt {
            let cleaned = quickPrompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                modalities.insert(.quickPrompt)
                modalityConfidences.append(quickPrompt.confidence)
                Self.accumulateTextScores(
                    cleaned,
                    weight: 1.15 * quickPrompt.confidence,
                    scores: &scores,
                    lensHint: &inferredLensHint,
                    targetExponent: &inferredTargetExponent
                )
            }
        }

        // Seleciona a intenção vencedora determinística
        let orderedKinds: [RoutedIntentKind] = [
            .celestialObserve, .zoomPowersOfTen, .diagnose, .build, .identify, .research
        ]
        var bestKind: RoutedIntentKind = .idle
        var bestScore: Float = 0.0
        for kind in orderedKinds {
            let score = scores[kind] ?? 0.0
            if score > bestScore {
                bestScore = score
                bestKind = kind
            }
        }

        guard bestScore > 0.0 else {
            return ResolvedIntent(
                kind: .idle,
                confidence: 1.0,
                spatialIntent: .none,
                lensRecommendation: .none,
                contributingModalities: modalities,
                probabilisticEnvelope: false
            )
        }

        // Confiança normalizada [0, 1]: média das confianças das modalidades ativas + bônus leve por consenso multimodal
        let baseConfidence: Float = modalityConfidences.isEmpty
            ? 0.0
            : (modalityConfidences.reduce(0, +) / Float(modalityConfidences.count))
        let multiModalityBonus: Float = modalities.count >= 2
            ? min(0.04, Float(modalities.count - 1) * 0.015)
            : 0.0
        let normalizedConfidence = min(1.0, max(0.0, baseConfidence + multiModalityBonus))

        let spatialIntent = Self.mapSpatialIntent(for: bestKind)
        let recommendation = Self.buildLensRecommendation(
            for: bestKind,
            lensHint: inferredLensHint,
            targetExponent: inferredTargetExponent
        )

        return ResolvedIntent(
            kind: bestKind,
            confidence: normalizedConfidence,
            spatialIntent: spatialIntent,
            lensRecommendation: recommendation,
            contributingModalities: modalities,
            probabilisticEnvelope: normalizedConfidence < Self.deterministicConfidenceThreshold
        )
    }

    // MARK: - Helpers de fusão e mapeamento

    private static func accumulateTextScores(
        _ rawText: String,
        weight: Float,
        scores: inout [RoutedIntentKind: Float],
        lensHint: inout UniversalLensCapability?,
        targetExponent: inout Float?
    ) {
        let lower = rawText.lowercased()

        if containsAny(lower, keywords: ["celestial", "j2000", "estrela", "constelacao", "constelação", "orbita", "órbita", "planeta", "galaxia", "galáxia", "sky", "star", "constellation", "orbit"]) {
            scores[.celestialObserve, default: 0] += 1.0 * weight
            targetExponent = targetExponent ?? 9.0
        }
        if containsAny(lower, keywords: ["zoom", "powers of ten", "atomo", "átomo", "molecular", "nano", "micro", "escala", "atomic", "scale"]) {
            scores[.zoomPowersOfTen, default: 0] += 0.95 * weight
            if containsAny(lower, keywords: ["atomo", "átomo", "nano", "molecular", "atomic"]) {
                targetExponent = -9.0
            } else if containsAny(lower, keywords: ["micro", "celula", "célula"]) {
                targetExponent = -5.0
            } else {
                targetExponent = targetExponent ?? 0.0
            }
        }
        if containsAny(lower, keywords: ["construir", "construcao", "construção", "fabricar", "bom", "cad", "dimensionar", "build", "construct", "fabricate"]) {
            scores[.build, default: 0] += 1.0 * weight
            lensHint = lensHint ?? .ndtCAD
        }
        if containsAny(lower, keywords: ["diagnosticar", "diagnostico", "diagnóstico", "anomalia", "fissura", "trinca", "termica", "térmica", "calor", "defeito", "diagnose", "crack", "thermal", "ndt"]) {
            scores[.diagnose, default: 0] += 1.0 * weight
            if containsAny(lower, keywords: ["termica", "térmica", "calor", "thermal", "em"]) {
                lensHint = .emThermal
            } else {
                lensHint = lensHint ?? .ndtCAD
            }
        }
        if containsAny(lower, keywords: ["identificar", "especie", "espécie", "planta", "solo", "mineral", "rocha", "identify", "species", "plant", "soil", "mineral"]) {
            scores[.identify, default: 0] += 0.95 * weight
            if containsAny(lower, keywords: ["mineral", "rocha", "quartzo", "rock"]) {
                lensHint = .mineralogy
            } else if containsAny(lower, keywords: ["planta", "solo", "folha", "plant", "soil"]) {
                lensHint = .botanySoil
            }
        }
        if containsAny(lower, keywords: ["pesquisar", "pesquisa", "artigo", "estudar", "referencia", "referência", "second brain", "research", "paper", "study"]) {
            scores[.research, default: 0] += 0.95 * weight
        }
    }

    private static func mapSpatialIntent(for kind: RoutedIntentKind) -> SpatialIntent {
        switch kind {
        case .idle:
            return .none
        case .research, .identify:
            return .research
        case .build:
            return .construction
        case .diagnose:
            return .metrology
        case .zoomPowersOfTen, .celestialObserve:
            return .powersOfTen
        }
    }

    private static func buildLensRecommendation(
        for kind: RoutedIntentKind,
        lensHint: UniversalLensCapability?,
        targetExponent: Float?
    ) -> LensRecommendation {
        switch kind {
        case .idle:
            return .none
        case .celestialObserve:
            return .coupleCelestialCompass(targetExponentM: max(targetExponent ?? 9.0, PowersOfTenZoom.celestialCouplingThresholdM))
        case .zoomPowersOfTen:
            return .setPowersOfTen(targetExponentM: targetExponent ?? -6.0)
        case .build:
            return .select(lensHint ?? .ndtCAD)
        case .diagnose:
            if lensHint == .emThermal {
                return .blend([.ndtCAD: 0.5, .emThermal: 0.5])
            }
            return .select(lensHint ?? .ndtCAD)
        case .identify:
            if lensHint == .botanySoil {
                return .blend([.botanySoil: 0.7, .emThermal: 0.3])
            }
            return .select(lensHint ?? .mineralogy)
        case .research:
            return .select(lensHint ?? .botanySoil)
        }
    }

    private static func containsAny(_ haystack: String, keywords: [String]) -> Bool {
        keywords.contains { haystack.contains($0) }
    }
}
