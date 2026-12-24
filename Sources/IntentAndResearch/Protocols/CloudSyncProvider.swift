import Foundation

/// Estado operacional do provedor de sincronização em nuvem.
public enum CloudSyncState: String, Codable, Sendable, Equatable {
    /// Fase 1 Edge-First: 100% local, zero chamadas de rede, custo fixo $0/mês.
    case localOnly
    case idle
    case syncing
    case error
}

/// Telemetria de sincronização e custo operacional.
public struct CloudSyncStatus: Codable, Sendable, Equatable {
    public let state: CloudSyncState
    public let pendingUploadCount: Int
    public let isNetworkEnabled: Bool
    public let estimatedMonthlyCostUSD: Double

    public init(
        state: CloudSyncState,
        pendingUploadCount: Int,
        isNetworkEnabled: Bool,
        estimatedMonthlyCostUSD: Double
    ) {
        self.state = state
        self.pendingUploadCount = pendingUploadCount
        self.isNetworkEnabled = isNetworkEnabled
        self.estimatedMonthlyCostUSD = estimatedMonthlyCostUSD
    }
}

/// Entrada de índice remoto de um artefato `.GSDX v10-OMNI` (contrato Fase 2).
public struct RemoteGSDXEntry: Codable, Sendable, Equatable {
    public let nodeID: UUID
    public let gsdxFilePath: String
    public let crc64XZ: UInt64
    public let updatedAtUnixSeconds: Double

    public init(
        nodeID: UUID,
        gsdxFilePath: String,
        crc64XZ: UInt64,
        updatedAtUnixSeconds: Double
    ) {
        self.nodeID = nodeID
        self.gsdxFilePath = gsdxFilePath
        self.crc64XZ = crc64XZ
        self.updatedAtUnixSeconds = updatedAtUnixSeconds
    }
}

/// Recibo determinístico de solicitação de upload.
public struct CloudUploadReceipt: Codable, Sendable, Equatable {
    public let nodeID: UUID
    public let enqueued: Bool
    public let deferredToPhase2: Bool

    public init(nodeID: UUID, enqueued: Bool, deferredToPhase2: Bool) {
        self.nodeID = nodeID
        self.enqueued = enqueued
        self.deferredToPhase2 = deferredToPhase2
    }
}

/// Protocolo plugável de sincronização em nuvem pronto para a Fase 2 sem refatoração de consumidores.
public protocol CloudSyncProvider: Sendable {
    func enqueueUpload(nodeID: UUID, gsdxURL: URL, crc64XZ: UInt64) async throws -> CloudUploadReceipt
    func fetchRemoteIndex() async throws -> [RemoteGSDXEntry]
    func syncStatus() async -> CloudSyncStatus
}

/// Implementação padrão da Fase 1 (Edge-First Soberano):
/// custo fixo $0/mês, zero chamadas de rede, substituível por plug-in de nuvem na Fase 2.
public actor LocalOnlySyncProvider: CloudSyncProvider {
    private var deferredNodeIDs: [UUID] = []

    public init() {}

    /// Quantidade de solicitações registradas localmente como adiadas para a Fase 2 (sem rede).
    public var deferredRequestsCount: Int {
        deferredNodeIDs.count
    }

    public func enqueueUpload(nodeID: UUID, gsdxURL: URL, crc64XZ: UInt64) async throws -> CloudUploadReceipt {
        _ = gsdxURL
        _ = crc64XZ
        deferredNodeIDs.append(nodeID)
        return CloudUploadReceipt(nodeID: nodeID, enqueued: false, deferredToPhase2: true)
    }

    public func fetchRemoteIndex() async throws -> [RemoteGSDXEntry] {
        // Fase 1 Edge-First: nenhuma chamada de rede é efetuada.
        return []
    }

    public func syncStatus() async -> CloudSyncStatus {
        CloudSyncStatus(
            state: .localOnly,
            pendingUploadCount: 0,
            isNetworkEnabled: false,
            estimatedMonthlyCostUSD: 0.0
        )
    }
}
