import Foundation
import SpatialUI
#if canImport(StoreKit)
import StoreKit
#endif

/// Planos de licenciamento nativos do Arboris AI OS (Edge-First).
public enum ArborisTier: String, Codable, CaseIterable, Sendable, Equatable {
    case free
    case pro
}

/// Capacidades controladas por entitlement no Arboris AI OS.
public enum ArborisFeature: String, Codable, CaseIterable, Sendable, Equatable {
    case gsdxCapture
    case universalLensBasic
    case parametricBOM
    case unlimitedSecondBrain
    case powersOfTenFull
    case deepResearchMCP

    /// Nível mínimo requerido para a funcionalidade.
    public var minimumTier: ArborisTier {
        switch self {
        case .gsdxCapture, .universalLensBasic:
            return .free
        case .parametricBOM, .unlimitedSecondBrain, .powersOfTenFull, .deepResearchMCP:
            return .pro
        }
    }
}

/// Diretiva espacial 3D diegética emitida quando uma capacidade requer upgrade para `pro`.
/// Nunca abre modal ou paywall 2D: projeta o controle na Gota-Mãe / painel curvo `CB-06`.
public struct DiegeticUpgradeDirective: Sendable, Equatable {
    public let requestedFeature: ArborisFeature
    public let requiredTier: ArborisTier
    public let targetPlaten: PlatenID
    public let motherDropTargetState: MotherDropState
    public let productIdentifier: String
    /// Invariante arquitetural Zero-WIMP: sempre `false` (0% paywall 2D).
    public let uses2DPaywall: Bool

    public init(
        requestedFeature: ArborisFeature,
        requiredTier: ArborisTier = .pro,
        targetPlaten: PlatenID = .cb06BuildFabrication,
        motherDropTargetState: MotherDropState = .st6ActiveCapsule,
        productIdentifier: String = StoreKitGate.proProductIdentifier
    ) {
        self.requestedFeature = requestedFeature
        self.requiredTier = requiredTier
        self.targetPlaten = targetPlaten
        self.motherDropTargetState = motherDropTargetState
        self.productIdentifier = productIdentifier
        self.uses2DPaywall = false
    }
}

/// Decisão determinística de acesso para uma funcionalidade do Arboris AI OS.
public enum FeatureAccessDecision: Sendable, Equatable {
    case granted(tier: ArborisTier)
    case requiresDiegeticUpgrade(DiegeticUpgradeDirective)
}

/// Gate de entitlements StoreKit 2 com controle 3D diegético (0% paywall 2D)
/// e fallback determinístico testável fora da Apple (Swift 6 Linux).
public final class StoreKitGate: @unchecked Sendable {
    public static let proProductIdentifier = "ai.arboris.os.pro.annual"

    /// Invariante arquitetural explícita: 0% paywall 2D (toda oferta é 3D diegética na Gota-Mãe / CB-06).
    public let uses2DPaywall: Bool = false

    private let lock = NSLock()
    private var tierStorage: ArborisTier

    public var currentTier: ArborisTier {
        lock.lock()
        defer { lock.unlock() }
        return tierStorage
    }

    public init(initialTier: ArborisTier = .free) {
        self.tierStorage = initialTier
    }

    /// Atualiza deterministicamente o entitlement local (ex.: após verificação StoreKit 2 ou testes).
    public func setTier(_ tier: ArborisTier) {
        lock.lock()
        tierStorage = tier
        lock.unlock()
    }

    /// Verifica se uma funcionalidade específica está liberada no tier atual.
    public func isFeatureUnlocked(_ feature: ArborisFeature) -> Bool {
        let tier = currentTier
        switch (tier, feature.minimumTier) {
        case (.pro, _):
            return true
        case (.free, .free):
            return true
        case (.free, .pro):
            return false
        }
    }

    /// Avalia acesso e, se bloqueado, retorna uma diretiva 3D diegética (CB-06 / Gota-Mãe) sem paywall 2D.
    public func evaluateAccess(to feature: ArborisFeature) -> FeatureAccessDecision {
        let tier = currentTier
        if isFeatureUnlocked(feature) {
            return .granted(tier: tier)
        }
        return .requiresDiegeticUpgrade(
            DiegeticUpgradeDirective(
                requestedFeature: feature,
                requiredTier: feature.minimumTier,
                targetPlaten: .cb06BuildFabrication,
                motherDropTargetState: .st6ActiveCapsule,
                productIdentifier: Self.proProductIdentifier
            )
        )
    }

    #if canImport(StoreKit)
    /// Sincroniza entitlements ativos diretamente via StoreKit 2 (`AppTransaction.shared` + `Transaction.currentEntitlements`).
    /// Em builds sideloaded / sem App Store, degrada graciosamente para `.free` sem travar o boot.
    public func refreshEntitlementsFromStoreKit() async -> ArborisTier {
        do {
            let appTransactionResult = try await AppTransaction.shared
            guard case .verified = appTransactionResult else {
                setTier(.free)
                return .free
            }
        } catch {
            setTier(.free)
            return .free
        }

        var resolvedTier: ArborisTier = .free
        for await verificationResult in Transaction.currentEntitlements {
            if Task.isCancelled {
                break
            }
            if case .verified(let transaction) = verificationResult,
               transaction.productID == Self.proProductIdentifier,
               transaction.revocationDate == nil {
                resolvedTier = .pro
                break
            }
        }
        setTier(resolvedTier)
        return resolvedTier
    }
    #endif
}
