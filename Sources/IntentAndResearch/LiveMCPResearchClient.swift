import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Contrato de transporte HTTP injetável e `Sendable` para testes 100% determinísticos sem internet ao vivo.
public protocol HTTPTransport: Sendable {
    func fetch(url: URL, timeoutSeconds: TimeInterval) async throws -> (Data, Int)
}

/// Implementação padrão de transporte HTTP baseada em `URLSession` (compatível Linux + Apple).
public struct URLSessionHTTPTransport: HTTPTransport, Sendable {
    public init() {}

    public func fetch(url: URL, timeoutSeconds: TimeInterval) async throws -> (Data, Int) {
        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.httpMethod = "GET"
        request.setValue("ArborisAIOS/1.3 (Clean-Room Edge-First)", forHTTPHeaderField: "User-Agent")

        #if canImport(FoundationNetworking)
        return try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                continuation.resume(returning: (data ?? Data(), statusCode))
            }
            task.resume()
        }
        #else
        let (data, response) = try await URLSession.shared.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, statusCode)
        #endif
    }
}

/// Cliente MCP científico ao vivo para APIs públicas gratuitas ($0/mês, sem API key):
/// - **iNaturalist** (taxonomia de plantas/animais)
/// - **GBIF** (biodiversidade)
/// - **PubChem** (química/molecular)
/// - **Open-Meteo** (microclima/atmosfera local)
///
/// Consulta sempre o `OfflineFirstResearchRouter` local (Second Brain) primeiro e só marca
/// `truthmodeVerified = true` quando recebe HTTP 200 com payload válido e citação/URL real.
public struct LiveMCPResearchClient: ResearchProvider, Sendable {
    public let secondBrain: SecondBrainStore
    public let transport: any HTTPTransport
    public let isOnline: Bool
    public let timeoutSeconds: TimeInterval
    public let observerLocation: GeographicCoordinate?
    public let supportedConnectors: [MCPResearchConnector]

    public init(
        secondBrain: SecondBrainStore,
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        isOnline: Bool = true,
        timeoutSeconds: TimeInterval = 8.0,
        observerLocation: GeographicCoordinate? = nil
    ) {
        self.secondBrain = secondBrain
        self.transport = transport
        self.isOnline = isOnline
        self.timeoutSeconds = timeoutSeconds
        self.observerLocation = observerLocation
        self.supportedConnectors = [.iNaturalist, .gbif, .pubChem, .openMeteo]
    }

    public func execute(query: ResearchQuery) async throws -> ResearchResult {
        // 1. Consulta prioritária no Second Brain local via OfflineFirstResearchRouter (custo $0, 0 rede)
        let localRouter = OfflineFirstResearchRouter(
            secondBrain: secondBrain,
            externalProvider: nil,
            isOnline: false
        )
        let localResult = try await localRouter.execute(query: query)
        if localResult.status == .verifiedLocalMemory && localResult.truthmodeVerified {
            return localResult
        }

        // 2. Se offline ou consulta vazia, retorna obrigatoriamente offlineUnverified (Truthmode)
        let trimmed = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isOnline, !trimmed.isEmpty else {
            return Self.unverifiedFallback(for: query.text)
        }

        // 3. Escala para os conectores científicos públicos adequados
        let orderedConnectors = selectConnectorOrder(for: query)
        for connector in orderedConnectors {
            if let verified = await queryConnector(connector, queryText: trimmed) {
                return verified
            }
        }

        // 4. Truthmode estrito: falha de rede, timeout, HTTP != 200 ou resposta vazia -> offlineUnverified
        return Self.unverifiedFallback(for: query.text)
    }

    // MARK: - Roteamento e execução por conector público gratuito

    private func selectConnectorOrder(for query: ResearchQuery) -> [MCPResearchConnector] {
        let supported = Set(supportedConnectors)
        let preferred = query.preferredConnectors.filter { supported.contains($0) }
        if preferred.count == 1 {
            return preferred
        }

        let lower = query.text.lowercased()
        var candidates: [MCPResearchConnector] = []

        if Self.containsAny(lower, ["clima", "tempo", "temperatura", "vento", "chuva", "weather", "microclima", "forecast", "meteo"]) {
            candidates.append(.openMeteo)
        }
        if Self.containsAny(lower, ["formula", "fórmula", "molecular", "quimic", "químic", "composto", "pubchem", "compound", "molecule", "acid", "water", "caffeine", "glucose", "ethanol"]) {
            candidates.append(.pubChem)
        }
        if query.category == .plant || query.category == .animal
            || Self.containsAny(lower, ["planta", "especie", "espécie", "animal", "arvore", "árvore", "botan", "fauna", "flora", "species", "taxon"]) {
            candidates.append(contentsOf: [.iNaturalist, .gbif])
        }

        let baseOrder = preferred.isEmpty ? supportedConnectors : preferred
        for connector in baseOrder where !candidates.contains(connector) {
            candidates.append(connector)
        }
        return candidates.filter { supported.contains($0) }
    }

    private func queryConnector(
        _ connector: MCPResearchConnector,
        queryText: String
    ) async -> ResearchResult? {
        switch connector {
        case .iNaturalist:
            return await fetchINaturalist(queryText: queryText)
        case .gbif:
            return await fetchGBIF(queryText: queryText)
        case .pubChem:
            return await fetchPubChem(queryText: queryText)
        case .openMeteo:
            return await fetchOpenMeteo(queryText: queryText)
        case .usgs, .nasaJPL:
            return nil
        }
    }

    private func fetchINaturalist(queryText: String) async -> ResearchResult? {
        var components = URLComponents(string: "https://api.inaturalist.org/v1/taxa")
        components?.queryItems = [
            URLQueryItem(name: "q", value: queryText),
            URLQueryItem(name: "per_page", value: "3")
        ]
        guard let url = components?.url else { return nil }
        guard let data = await fetch200Data(url: url) else { return nil }

        struct Response: Decodable {
            struct Taxon: Decodable {
                let id: Int
                let name: String
                let rank: String?
                let preferred_common_name: String?
            }
            let results: [Taxon]
        }

        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let first = decoded.results.first,
              !first.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let common = first.preferred_common_name.map { " (\($0))" } ?? ""
        let rank = first.rank.map { " [\($0)]" } ?? ""
        let citation = "iNaturalist:\(first.id) | \(url.absoluteString)"
        return ResearchResult(
            query: queryText,
            status: .verifiedExternal,
            truthmodeVerified: true,
            summary: "iNaturalist taxon: \(first.name)\(common)\(rank).",
            citations: [citation],
            matchedMemoryNodeIDs: [],
            sourceConnectors: [.iNaturalist]
        )
    }

    private func fetchGBIF(queryText: String) async -> ResearchResult? {
        var components = URLComponents(string: "https://api.gbif.org/v1/species/match")
        components?.queryItems = [URLQueryItem(name: "name", value: queryText)]
        guard let url = components?.url else { return nil }
        guard let data = await fetch200Data(url: url) else { return nil }

        struct Response: Decodable {
            let usageKey: Int?
            let scientificName: String?
            let canonicalName: String?
            let matchType: String?
            let kingdom: String?
            let family: String?
        }

        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let matchType = decoded.matchType,
              matchType.uppercased() != "NONE",
              let name = decoded.scientificName ?? decoded.canonicalName,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let keyPart = decoded.usageKey.map { "GBIF:\($0)" } ?? "GBIF:match"
        let familyPart = decoded.family.map { ", family: \($0)" } ?? ""
        let kingdomPart = decoded.kingdom.map { " (\( $0 )\(familyPart))" } ?? ""
        let citation = "\(keyPart) | \(url.absoluteString)"
        return ResearchResult(
            query: queryText,
            status: .verifiedExternal,
            truthmodeVerified: true,
            summary: "GBIF species match (\(matchType)): \(name)\(kingdomPart).",
            citations: [citation],
            matchedMemoryNodeIDs: [],
            sourceConnectors: [.gbif]
        )
    }

    private func fetchPubChem(queryText: String) async -> ResearchResult? {
        guard let encodedName = queryText.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              !encodedName.isEmpty,
              let url = URL(
                string: "https://pubchem.ncbi.nlm.nih.gov/rest/pug/compound/name/\(encodedName)/property/MolecularFormula,MolecularWeight/JSON"
              ) else {
            return nil
        }
        guard let data = await fetch200Data(url: url) else { return nil }

        struct FlexibleScalar: Decodable {
            let stringValue: String
            init(from decoder: any Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let str = try? container.decode(String.self) {
                    self.stringValue = str
                } else if let dbl = try? container.decode(Double.self) {
                    self.stringValue = String(dbl)
                } else {
                    throw DecodingError.typeMismatch(
                        String.self,
                        .init(codingPath: decoder.codingPath, debugDescription: "Expected String or Double")
                    )
                }
            }
        }

        struct Response: Decodable {
            struct Table: Decodable {
                struct Property: Decodable {
                    let CID: Int
                    let MolecularFormula: String
                    let MolecularWeight: FlexibleScalar
                }
                let Properties: [Property]
            }
            let PropertyTable: Table
        }

        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let prop = decoded.PropertyTable.Properties.first,
              !prop.MolecularFormula.isEmpty else {
            return nil
        }

        let citation = "PubChem:CID\(prop.CID) | \(url.absoluteString)"
        return ResearchResult(
            query: queryText,
            status: .verifiedExternal,
            truthmodeVerified: true,
            summary: "PubChem CID \(prop.CID): formula \(prop.MolecularFormula), molecular weight \(prop.MolecularWeight.stringValue) g/mol.",
            citations: [citation],
            matchedMemoryNodeIDs: [],
            sourceConnectors: [.pubChem]
        )
    }

    private func fetchOpenMeteo(queryText: String) async -> ResearchResult? {
        guard let coords = resolveCoordinates(from: queryText) else { return nil }
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", coords.latitudeDeg)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", coords.longitudeDeg)),
            URLQueryItem(name: "current_weather", value: "true")
        ]
        guard let url = components?.url else { return nil }
        guard let data = await fetch200Data(url: url) else { return nil }

        struct Response: Decodable {
            struct CurrentWeather: Decodable {
                let temperature: Double
                let windspeed: Double
                let weathercode: Int
                let time: String
            }
            let current_weather: CurrentWeather
        }

        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            return nil
        }

        let cw = decoded.current_weather
        let citation = "Open-Meteo:\(cw.time) | \(url.absoluteString)"
        return ResearchResult(
            query: queryText,
            status: .verifiedExternal,
            truthmodeVerified: true,
            summary: "Open-Meteo (\(cw.time)): \(cw.temperature)°C, wind \(cw.windspeed) km/h, WMO code \(cw.weathercode).",
            citations: [citation],
            matchedMemoryNodeIDs: [],
            sourceConnectors: [.openMeteo]
        )
    }

    private func resolveCoordinates(from queryText: String) -> GeographicCoordinate? {
        if let observerLocation {
            return observerLocation
        }
        // Permite consulta explícita "lat,lon" quando observerLocation não foi fornecido
        let parts = queryText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2,
           let lat = Double(parts[0]),
           let lon = Double(parts[1]),
           let parsed = try? GeographicCoordinate(latitudeDeg: lat, longitudeDeg: lon) {
            return parsed
        }
        return nil
    }

    private func fetch200Data(url: URL) async -> Data? {
        do {
            let (data, statusCode) = try await transport.fetch(url: url, timeoutSeconds: timeoutSeconds)
            guard statusCode == 200, !data.isEmpty else { return nil }
            return data
        } catch {
            return nil
        }
    }

    private static func unverifiedFallback(for queryText: String) -> ResearchResult {
        ResearchResult(
            query: queryText,
            status: .offlineUnverified,
            truthmodeVerified: false,
            summary: "Truthmode offline/unverified: nenhuma resposta científica confirmada para '\(queryText)'.",
            citations: [],
            matchedMemoryNodeIDs: [],
            sourceConnectors: []
        )
    }

    private static func containsAny(_ text: String, _ keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }
}
