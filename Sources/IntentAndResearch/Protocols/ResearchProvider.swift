import Foundation

/// Catálogo de conectores científicos abertos integrados via contrato JSON-RPC 2.0 MCP.
public enum MCPResearchConnector: String, CaseIterable, Codable, Sendable, Equatable {
    case usgs
    case iNaturalist
    case gbif
    case pubChem
    case nasaJPL
    case openMeteo

    public var displayName: String {
        switch self {
        case .usgs:        return "USGS Geological & Water Science"
        case .iNaturalist: return "iNaturalist Biodiversity Observations"
        case .gbif:        return "GBIF Global Biodiversity Information Facility"
        case .pubChem:     return "NIH PubChem Chemical & Molecular Index"
        case .nasaJPL:     return "NASA JPL Horizons & Ephemeris"
        case .openMeteo:   return "Open-Meteo Atmospheric & Microclimate"
        }
    }

    public var mcpToolName: String {
        "arboris.mcp.\(rawValue).query"
    }
}

/// Envelope de requisição JSON-RPC 2.0 MCP para conectores científicos.
public struct MCPJSONRPCRequest: Codable, Sendable, Equatable {
    public let jsonrpc: String
    public let id: String
    public let method: String
    public let params: [String: String]

    public init(id: String, connector: MCPResearchConnector, queryText: String) {
        self.jsonrpc = "2.0"
        self.id = id
        self.method = "tools/call"
        self.params = [
            "name": connector.mcpToolName,
            "query": queryText
        ]
    }
}

/// Consulta científica estruturada com contexto opcional de memória espacial 3D.
public struct ResearchQuery: Sendable, Equatable {
    public let text: String
    public let category: SpatialMemoryCategory?
    public let near: SIMD3<Float>?
    public let maxRadiusMeters: Float?
    public let preferredConnectors: [MCPResearchConnector]

    public init(
        text: String,
        category: SpatialMemoryCategory? = nil,
        near: SIMD3<Float>? = nil,
        maxRadiusMeters: Float? = nil,
        preferredConnectors: [MCPResearchConnector] = MCPResearchConnector.allCases
    ) {
        self.text = text
        self.category = category
        self.near = near
        self.maxRadiusMeters = maxRadiusMeters
        self.preferredConnectors = preferredConnectors
    }
}

/// Estado Truthmode do resultado de pesquisa científica.
public enum ResearchStatus: String, Codable, Sendable, Equatable {
    case verifiedLocalMemory
    case verifiedExternal
    case offlineUnverified
}

/// Resultado de pesquisa com rastreabilidade explícita de verificação Truthmode.
public struct ResearchResult: Codable, Sendable, Equatable {
    public let query: String
    public let status: ResearchStatus
    /// Obrigatório em Truthmode: `false` sempre que offline ou sem confirmação verificada.
    public let truthmodeVerified: Bool
    public let summary: String
    public let citations: [String]
    public let matchedMemoryNodeIDs: [UUID]
    public let sourceConnectors: [MCPResearchConnector]

    public init(
        query: String,
        status: ResearchStatus,
        truthmodeVerified: Bool,
        summary: String,
        citations: [String] = [],
        matchedMemoryNodeIDs: [UUID] = [],
        sourceConnectors: [MCPResearchConnector] = []
    ) {
        self.query = query
        self.status = status
        // Invariante Truthmode: status offlineUnverified jamais pode ser marcado como verificado.
        self.truthmodeVerified = (status == .offlineUnverified) ? false : truthmodeVerified
        self.summary = summary
        self.citations = citations
        self.matchedMemoryNodeIDs = matchedMemoryNodeIDs
        self.sourceConnectors = sourceConnectors
    }
}

/// Protocolo MCP (JSON-RPC 2.0) desacoplado para provedores de pesquisa científica.
public protocol ResearchProvider: Sendable {
    var supportedConnectors: [MCPResearchConnector] { get }
    func execute(query: ResearchQuery) async throws -> ResearchResult
}

/// Roteador Offline-First de pesquisa científica sob protocolo estrito **Truthmode**:
/// 1) Consulta primeiro o `SecondBrainStore` local;
/// 2) Se online e houver provedor externo confirmado, encaminha via MCP;
/// 3) Caso offline ou sem evidência confirmada, retorna obrigatoriamente
///    `status = .offlineUnverified` e `truthmodeVerified = false` (proibido alucinar fatos).
public struct OfflineFirstResearchRouter: ResearchProvider, Sendable {
    public let secondBrain: SecondBrainStore
    public let externalProvider: (any ResearchProvider)?
    public let isOnline: Bool
    public let supportedConnectors: [MCPResearchConnector]

    public init(
        secondBrain: SecondBrainStore,
        externalProvider: (any ResearchProvider)? = nil,
        isOnline: Bool = false,
        supportedConnectors: [MCPResearchConnector] = MCPResearchConnector.allCases
    ) {
        self.secondBrain = secondBrain
        self.externalProvider = externalProvider
        self.isOnline = isOnline
        self.supportedConnectors = supportedConnectors
    }

    /// Gera um envelope JSON-RPC 2.0 MCP determinístico para um conector científico específico.
    public func makeJSONRPCRequest(
        for query: ResearchQuery,
        connector: MCPResearchConnector,
        requestID: String = UUID().uuidString
    ) -> MCPJSONRPCRequest {
        MCPJSONRPCRequest(id: requestID, connector: connector, queryText: query.text)
    }

    public func execute(query: ResearchQuery) async throws -> ResearchResult {
        // 1. Consulta prioritária no Second Brain local (Edge-First, latência zero, custo $0)
        let localMatches = secondBrain.search(
            query: query.text,
            category: query.category,
            near: query.near,
            maxRadiusMeters: query.maxRadiusMeters
        )
        if !localMatches.isEmpty {
            let citations = Array(Set(localMatches.flatMap(\.researchCitations))).sorted()
            let labels = localMatches.map(\.label).joined(separator: ", ")
            return ResearchResult(
                query: query.text,
                status: .verifiedLocalMemory,
                truthmodeVerified: true,
                summary: "Local Second Brain match(es): \(labels).",
                citations: citations,
                matchedMemoryNodeIDs: localMatches.map(\.id),
                sourceConnectors: []
            )
        }

        // 2. Consulta externa MCP somente se online e com provedor externo explícito
        if isOnline, let external = externalProvider {
            let externalResult = try await external.execute(query: query)
            if externalResult.truthmodeVerified && externalResult.status == .verifiedExternal {
                return externalResult
            }
        }

        // 3. Truthmode estrito: offline ou sem confirmação -> nunca inventar fatos científicos
        return ResearchResult(
            query: query.text,
            status: .offlineUnverified,
            truthmodeVerified: false,
            summary: "Truthmode offline/unverified: nenhuma memória local ou evidência externa confirmada para '\(query.text)'.",
            citations: [],
            matchedMemoryNodeIDs: [],
            sourceConnectors: []
        )
    }
}
