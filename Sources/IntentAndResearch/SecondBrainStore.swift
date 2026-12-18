import Foundation

/// Categorias canônicas de memória espacial persistidas no Second Brain local.
public enum SpatialMemoryCategory: String, Codable, CaseIterable, Sendable, Equatable {
    case object
    case plant
    case animal
    case soil
    case scenario
    case structure
}

/// Coordenada espacial 3D serializável com interoperabilidade direta para `SIMD3<Float>` e tupla `(Float, Float, Float)`.
public struct SpatialAnchor3D: Codable, Sendable, Equatable {
    public let x: Float
    public let y: Float
    public let z: Float

    public init(x: Float, y: Float, z: Float) {
        self.x = x
        self.y = y
        self.z = z
    }

    public init(_ vector: SIMD3<Float>) {
        self.x = vector.x
        self.y = vector.y
        self.z = vector.z
    }

    public init(_ tuple: (Float, Float, Float)) {
        self.x = tuple.0
        self.y = tuple.1
        self.z = tuple.2
    }

    public var simd: SIMD3<Float> {
        SIMD3<Float>(x, y, z)
    }

    public var tuple: (Float, Float, Float) {
        (x, y, z)
    }

    public func distance(to other: SIMD3<Float>) -> Float {
        let dx = x - other.x
        let dy = y - other.y
        let dz = z - other.z
        return (dx * dx + dy * dy + dz * dz).squareRoot()
    }
}

/// Nó espacial do Second Brain vinculado a um arquivo `.GSDX v10-OMNI` local.
public struct SpatialMemoryNode: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let gsdxFilePath: String
    public let anchorXYZ: SpatialAnchor3D
    public let label: String
    public let category: SpatialMemoryCategory
    public let measurementsMM: [String: Float]
    public let notes: String
    public let researchCitations: [String]
    public let lensRecipeHash: UInt32
    public let createdAtUnixSeconds: Double

    public init(
        id: UUID = UUID(),
        gsdxFilePath: String,
        anchorXYZ: SIMD3<Float>,
        label: String,
        category: SpatialMemoryCategory,
        measurementsMM: [String: Float] = [:],
        notes: String = "",
        researchCitations: [String] = [],
        lensRecipeHash: UInt32 = 0,
        createdAtUnixSeconds: Double = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.gsdxFilePath = gsdxFilePath
        self.anchorXYZ = SpatialAnchor3D(anchorXYZ)
        self.label = label
        self.category = category
        self.measurementsMM = measurementsMM
        self.notes = notes
        self.researchCitations = researchCitations
        self.lensRecipeHash = lensRecipeHash
        self.createdAtUnixSeconds = createdAtUnixSeconds
    }

    public init(
        id: UUID = UUID(),
        gsdxFilePath: String,
        anchorTuple: (Float, Float, Float),
        label: String,
        category: SpatialMemoryCategory,
        measurementsMM: [String: Float] = [:],
        notes: String = "",
        researchCitations: [String] = [],
        lensRecipeHash: UInt32 = 0,
        createdAtUnixSeconds: Double = Date().timeIntervalSince1970
    ) {
        self.init(
            id: id,
            gsdxFilePath: gsdxFilePath,
            anchorXYZ: SIMD3<Float>(anchorTuple.0, anchorTuple.1, anchorTuple.2),
            label: label,
            category: category,
            measurementsMM: measurementsMM,
            notes: notes,
            researchCitations: researchCitations,
            lensRecipeHash: lensRecipeHash,
            createdAtUnixSeconds: createdAtUnixSeconds
        )
    }
}

/// Erros explícitos do índice persistente do Second Brain.
public enum SecondBrainStoreError: Error, Equatable, Sendable {
    case missingStorageURL
    case invalidSearchRadius(Float)
}

private struct SecondBrainSnapshot: Codable {
    let schemaVersion: Int
    let nodes: [SpatialMemoryNode]
}

/// Índice local persistente (JSON atômico + referências a arquivos `.GSDX v10-OMNI`)
/// com busca combinada por texto, categoria e proximidade espacial 3D.
public final class SecondBrainStore: @unchecked Sendable {
    private static let currentSchemaVersion = 1

    private let lock = NSLock()
    private var nodesByID: [UUID: SpatialMemoryNode] = [:]
    public let storageURL: URL?

    public init(storageURL: URL? = nil) throws {
        self.storageURL = storageURL
        if let url = storageURL, FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            let snapshot = try JSONDecoder().decode(SecondBrainSnapshot.self, from: data)
            for node in snapshot.nodes {
                nodesByID[node.id] = node
            }
        }
    }

    private init(inMemoryOnly: Void) {
        self.storageURL = nil
    }

    /// Instância em memória garantida sem I/O de disco (fallback não-lançável para boot seguro).
    public static func inMemory() -> SecondBrainStore {
        SecondBrainStore(inMemoryOnly: ())
    }

    /// Carrega um índice Second Brain já persistido em disco.
    public static func load(from url: URL) throws -> SecondBrainStore {
        try SecondBrainStore(storageURL: url)
    }

    /// Quantidade total de nós espaciais indexados.
    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return nodesByID.count
    }

    /// Todos os nós espaciais ordenados deterministicamente por timestamp de criação e ID.
    public var allNodes: [SpatialMemoryNode] {
        lock.lock()
        defer { lock.unlock() }
        return nodesByID.values.sorted { lhs, rhs in
            if lhs.createdAtUnixSeconds != rhs.createdAtUnixSeconds {
                return lhs.createdAtUnixSeconds < rhs.createdAtUnixSeconds
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// Recupera um nó espacial específico pelo identificador.
    public func node(id: UUID) -> SpatialMemoryNode? {
        lock.lock()
        defer { lock.unlock() }
        return nodesByID[id]
    }

    /// Insere ou atualiza um nó espacial e persiste atomicamente em disco se `storageURL` estiver configurado.
    public func upsert(_ node: SpatialMemoryNode) throws {
        lock.lock()
        nodesByID[node.id] = node
        let snapshotNodes = Array(nodesByID.values).sorted { $0.id.uuidString < $1.id.uuidString }
        lock.unlock()

        if let url = storageURL {
            try Self.writeAtomically(nodes: snapshotNodes, to: url)
        }
    }

    /// Remove um nó espacial do índice e persiste atomicamente em disco se `storageURL` estiver configurado.
    @discardableResult
    public func remove(id: UUID) throws -> SpatialMemoryNode? {
        lock.lock()
        let removed = nodesByID.removeValue(forKey: id)
        let snapshotNodes = Array(nodesByID.values).sorted { $0.id.uuidString < $1.id.uuidString }
        lock.unlock()

        if let url = storageURL {
            try Self.writeAtomically(nodes: snapshotNodes, to: url)
        }
        return removed
    }

    /// Busca determinística combinando texto, categoria e proximidade espacial 3D.
    public func search(
        query: String? = nil,
        category: SpatialMemoryCategory? = nil,
        near center: SIMD3<Float>? = nil,
        maxRadiusMeters: Float? = nil
    ) -> [SpatialMemoryNode] {
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let radius = maxRadiusMeters.map { max(0, $0) }

        lock.lock()
        let snapshot = Array(nodesByID.values)
        lock.unlock()

        let filtered = snapshot.filter { node in
            if let category, node.category != category {
                return false
            }
            if !trimmedQuery.isEmpty {
                let matchesLabel = node.label.lowercased().contains(trimmedQuery)
                let matchesNotes = node.notes.lowercased().contains(trimmedQuery)
                let matchesCitation = node.researchCitations.contains {
                    $0.lowercased().contains(trimmedQuery)
                }
                if !(matchesLabel || matchesNotes || matchesCitation) {
                    return false
                }
            }
            if let center, let radius {
                if node.anchorXYZ.distance(to: center) > radius {
                    return false
                }
            }
            return true
        }

        if let center {
            return filtered.sorted { lhs, rhs in
                let d1 = lhs.anchorXYZ.distance(to: center)
                let d2 = rhs.anchorXYZ.distance(to: center)
                if d1 != d2 { return d1 < d2 }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }
        return filtered.sorted { lhs, rhs in
            if lhs.createdAtUnixSeconds != rhs.createdAtUnixSeconds {
                return lhs.createdAtUnixSeconds > rhs.createdAtUnixSeconds
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// Salva atomicamente o índice completo em disco em JSON determinístico.
    public func save(to url: URL? = nil) throws {
        guard let targetURL = url ?? storageURL else {
            throw SecondBrainStoreError.missingStorageURL
        }
        lock.lock()
        let snapshotNodes = Array(nodesByID.values).sorted { $0.id.uuidString < $1.id.uuidString }
        lock.unlock()
        try Self.writeAtomically(nodes: snapshotNodes, to: targetURL)
    }

    private static func writeAtomically(nodes: [SpatialMemoryNode], to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let snapshot = SecondBrainSnapshot(schemaVersion: currentSchemaVersion, nodes: nodes)
        let data = try encoder.encode(snapshot)
        try data.write(to: url, options: .atomic)
    }
}
