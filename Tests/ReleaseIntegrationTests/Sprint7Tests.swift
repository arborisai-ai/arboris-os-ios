import Foundation
import Testing
import GSDXOmni
import GSDXOmniC
import IntentAndResearch

private enum MockTransportError: Error {
    case simulatedNetworkOffline
}

private actor MockHTTPTransport: HTTPTransport {
    typealias Handler = @Sendable (URL) throws -> (Data, Int)
    private let handler: Handler
    private(set) var callCount: Int = 0

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func fetch(url: URL, timeoutSeconds: TimeInterval) async throws -> (Data, Int) {
        _ = timeoutSeconds
        callCount += 1
        return try handler(url)
    }
}

@Suite("Sprint 7 — Live MCP Research Client & GSDX BOM Exporter Suite")
struct Sprint7Tests {

    @Test("Parsing real dos JSONs de iNaturalist, GBIF, PubChem e Open-Meteo -> truthmodeVerified == true")
    func liveMCPRealJSONParsingAllFourAPIs() async throws {
        let transport = MockHTTPTransport { url in
            let host = url.host ?? ""
            switch host {
            case "api.inaturalist.org":
                let json = """
                {"total_results":1,"results":[{"id":53618,"name":"Araucaria angustifolia","rank":"species","preferred_common_name":"Paraná Pine"}]}
                """
                return (Data(json.utf8), 200)
            case "api.gbif.org":
                let json = """
                {"usageKey":2684940,"scientificName":"Araucaria angustifolia (Bertol.) Kuntze","canonicalName":"Araucaria angustifolia","matchType":"EXACT","kingdom":"Plantae","family":"Araucariaceae"}
                """
                return (Data(json.utf8), 200)
            case "pubchem.ncbi.nlm.nih.gov":
                let json = """
                {"PropertyTable":{"Properties":[{"CID":2519,"MolecularFormula":"C8H10N4O2","MolecularWeight":"194.19"}]}}
                """
                return (Data(json.utf8), 200)
            case "api.open-meteo.com":
                let json = """
                {"latitude":-25.43,"longitude":-49.27,"current_weather":{"temperature":21.4,"windspeed":11.2,"weathercode":2,"time":"2026-12-24T19:00"}}
                """
                return (Data(json.utf8), 200)
            default:
                return (Data(), 404)
            }
        }

        let emptyBrain = try SecondBrainStore()
        let curitiba = try GeographicCoordinate(latitudeDeg: -25.4284, longitudeDeg: -49.2733, altitudeMeters: 935.0)
        let client = LiveMCPResearchClient(
            secondBrain: emptyBrain,
            transport: transport,
            isOnline: true,
            observerLocation: curitiba
        )

        // 1. iNaturalist
        let inat = try await client.execute(
            query: ResearchQuery(text: "Araucaria angustifolia", category: .plant, preferredConnectors: [.iNaturalist])
        )
        #expect(inat.status == .verifiedExternal)
        #expect(inat.truthmodeVerified == true)
        #expect(inat.sourceConnectors == [.iNaturalist])
        #expect(inat.summary.contains("Araucaria angustifolia"))
        #expect(inat.citations.first?.contains("https://api.inaturalist.org/v1/taxa") == true)

        // 2. GBIF
        let gbif = try await client.execute(
            query: ResearchQuery(text: "Araucaria angustifolia", category: .plant, preferredConnectors: [.gbif])
        )
        #expect(gbif.status == .verifiedExternal)
        #expect(gbif.truthmodeVerified == true)
        #expect(gbif.sourceConnectors == [.gbif])
        #expect(gbif.summary.contains("Araucariaceae"))
        #expect(gbif.citations.first?.contains("https://api.gbif.org/v1/species/match") == true)

        // 3. PubChem
        let pubchem = try await client.execute(
            query: ResearchQuery(text: "caffeine", preferredConnectors: [.pubChem])
        )
        #expect(pubchem.status == .verifiedExternal)
        #expect(pubchem.truthmodeVerified == true)
        #expect(pubchem.sourceConnectors == [.pubChem])
        #expect(pubchem.summary.contains("C8H10N4O2"))
        #expect(pubchem.summary.contains("194.19"))
        #expect(pubchem.citations.first?.contains("https://pubchem.ncbi.nlm.nih.gov/rest/pug/compound/name/caffeine") == true)

        // 4. Open-Meteo
        let meteo = try await client.execute(
            query: ResearchQuery(text: "microclima atual", preferredConnectors: [.openMeteo])
        )
        #expect(meteo.status == .verifiedExternal)
        #expect(meteo.truthmodeVerified == true)
        #expect(meteo.sourceConnectors == [.openMeteo])
        #expect(meteo.summary.contains("21.4"))
        #expect(meteo.citations.first?.contains("https://api.open-meteo.com/v1/forecast") == true)
    }

    @Test("Falha de rede, HTTP 500 e JSON inválido -> fallback obrigatório offlineUnverified (Truthmode)")
    func liveMCPFailuresFallbackToOfflineUnverified() async throws {
        let emptyBrain = try SecondBrainStore()

        // 1. Falha de rede / timeout
        let offlineClient = LiveMCPResearchClient(
            secondBrain: emptyBrain,
            transport: MockHTTPTransport { _ in throw MockTransportError.simulatedNetworkOffline },
            isOnline: true
        )
        let netFail = try await offlineClient.execute(
            query: ResearchQuery(text: "Quercus robur", preferredConnectors: [.iNaturalist])
        )
        #expect(netFail.status == .offlineUnverified)
        #expect(netFail.truthmodeVerified == false)
        #expect(netFail.citations.isEmpty)

        // 2. HTTP 500
        let http500Client = LiveMCPResearchClient(
            secondBrain: emptyBrain,
            transport: MockHTTPTransport { _ in (Data("{\"error\":\"server\"}".utf8), 500) },
            isOnline: true
        )
        let serverFail = try await http500Client.execute(
            query: ResearchQuery(text: "caffeine", preferredConnectors: [.pubChem])
        )
        #expect(serverFail.status == .offlineUnverified)
        #expect(serverFail.truthmodeVerified == false)
        #expect(serverFail.citations.isEmpty)

        // 3. JSON inválido / vazio
        let invalidJSONClient = LiveMCPResearchClient(
            secondBrain: emptyBrain,
            transport: MockHTTPTransport { _ in (Data("{corrupted-json".utf8), 200) },
            isOnline: true
        )
        let jsonFail = try await invalidJSONClient.execute(
            query: ResearchQuery(text: "Araucaria", preferredConnectors: [.gbif])
        )
        #expect(jsonFail.status == .offlineUnverified)
        #expect(jsonFail.truthmodeVerified == false)
        #expect(jsonFail.citations.isEmpty)

        // 4. Prioridade Offline-First: hit no SecondBrainStore não faz nenhuma chamada HTTP
        let localBrain = try SecondBrainStore()
        try localBrain.upsert(SpatialMemoryNode(
            gsdxFilePath: "/local/araucaria.gsdx",
            anchorXYZ: SIMD3<Float>(0, 0, 1),
            label: "Araucaria Local Cache",
            category: .plant,
            researchCitations: ["GBIF:2684940"]
        ))
        let spyTransport = MockHTTPTransport { _ in (Data(), 500) }
        let localFirstClient = LiveMCPResearchClient(
            secondBrain: localBrain,
            transport: spyTransport,
            isOnline: true
        )
        let localHit = try await localFirstClient.execute(
            query: ResearchQuery(text: "Araucaria")
        )
        #expect(localHit.status == .verifiedLocalMemory)
        #expect(localHit.truthmodeVerified == true)
        #expect(await spyTransport.callCount == 0)
    }

    @Test("GSDXBOMExporter: geração determinística de JSON e CSV a partir de .GSDX v10-OMNI via mmap")
    func gsdxBOMExporterJSONAndCSVFromMmapDocument() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("bom_export_\(UUID().uuidString).gsdx")
        defer { try? FileManager.default.removeItem(at: tmp) }

        var s1 = GsdxSplat24B()
        s1.pos_xyz = (0.1, 0.2, 1.5)
        s1.rgba_sh0 = (200, 180, 160, 255)
        var s2 = GsdxSplat24B()
        s2.pos_xyz = (0.3, 0.4, 1.6)
        s2.rgba_sh0 = (190, 170, 150, 255)

        var item1 = GsdxParametricItem64B()
        item1.primitive_id = 10
        item1.primitive_type = 1
        item1.material_code = 301
        item1.dimensions_mm = (4500.0, 6000.0, 120.0)
        item1.volume_cm3 = 324_000.0
        item1.estimated_mass_g = 194_400.0
        item1.tolerance_mm = 0.5

        var item2 = GsdxParametricItem64B()
        item2.primitive_id = 20
        item2.primitive_type = 2
        item2.material_code = 402
        item2.dimensions_mm = (1200.0, 200.0, 100.0)
        item2.volume_cm3 = 24_000.0
        item2.estimated_mass_g = 64_800.0
        item2.tolerance_mm = 0.25

        try GSDXOmniWriter().write(
            to: tmp,
            splats: [s1, s2],
            parametricItems: [item1, item2],
            truthmodeU95mm: 0.42
        )
        let doc = try GSDXOmniReader().read(from: tmp)

        let exporter = GSDXBOMExporter()
        let expectedCRCHex = GSDXBOMExporter.formatCRC64Hex(doc.header.crc64_xz)

        // Valida JSON determinístico
        let jsonData1 = try exporter.exportBOMJSON(from: doc)
        let jsonData2 = try exporter.exportBOMJSON(from: doc)
        #expect(jsonData1 == jsonData2)

        let decodedReport = try JSONDecoder().decode(GSDXBOMReport.self, from: jsonData1)
        #expect(decodedReport.formatVersion == "GSDX-v10-OMNI")
        #expect(decodedReport.splatCount == 2)
        #expect(decodedReport.parametricCount == 2)
        #expect(abs(decodedReport.truthmodeU95MM - 0.42) < 1e-4)
        #expect(decodedReport.crc64XZHex == expectedCRCHex)
        #expect(decodedReport.totalVolumeCM3 == 348_000.0)
        #expect(decodedReport.totalEstimatedMassG == 259_200.0)
        #expect(decodedReport.items.count == 2)
        #expect(decodedReport.items[0].dimXMM == 4500.0)
        #expect(decodedReport.items[1].estimatedMassG == 64_800.0)

        // Valida CSV determinístico
        let csv = exporter.exportBOMCSV(from: doc)
        #expect(csv.contains("crc64_xz=\(expectedCRCHex)"))
        #expect(csv.contains("splat_count=2"))
        #expect(csv.contains("truthmode_u95_mm=0.420"))
        #expect(csv.contains("total_volume_cm3=348000.000"))
        #expect(csv.contains("total_estimated_mass_g=259200.000"))
        #expect(csv.contains("10,1,301,0,4500.000,6000.000,120.000,324000.000,194400.000,0.500"))
        #expect(csv.contains("20,2,402,0,1200.000,200.000,100.000,24000.000,64800.000,0.250"))
    }
}
