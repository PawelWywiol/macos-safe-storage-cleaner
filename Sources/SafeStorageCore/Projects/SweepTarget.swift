import Foundation

/// One build artifact a project can be relieved of.
///
/// The path is always relative to a project directory and is never a bare name searched for
/// across the disk. That is the whole difference between this and `find . -name node_modules`:
/// a directory called `target` only qualifies when it sits next to a `Cargo.toml`, so a folder
/// of photos named `target` can never match.
public struct SweepTarget: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    /// What the user sees — the literal directory name.
    public let label: String
    /// The toolchain this belongs to, for grouping.
    public let ecosystem: String
    /// Path relative to the project directory. May contain separators (`node_modules/.vite`).
    public let relativePath: String
    /// Files that must exist in the project directory before this target applies.
    public let markers: [String]
    public let tier: Tier
    /// What is lost and what it costs to get back.
    public let reclaims: String
    /// URL backing the claim that this is regenerable output.
    public let source: String

    public init(
        id: String, label: String, ecosystem: String, relativePath: String, markers: [String],
        tier: Tier, reclaims: String, source: String
    ) {
        self.id = id
        self.label = label
        self.ecosystem = ecosystem
        self.relativePath = relativePath
        self.markers = markers
        self.tier = tier
        self.reclaims = reclaims
        self.source = source
    }

    /// First path component, used to prune the project walk: nothing worth finding lives
    /// inside a build artifact.
    var leadingComponent: String {
        relativePath.split(separator: "/").first.map(String.init) ?? relativePath
    }
}

/// The closed catalog of sweepable artifacts. Closed on purpose: a free-text directory name is
/// one typo away from `src`, and the user asked for checkboxes rather than commands.
public struct SweepCatalog: Sendable {

    public let targets: [SweepTarget]

    public init(targets: [SweepTarget]) {
        self.targets = targets
    }

    public func target(id: String) -> SweepTarget? {
        targets.first { $0.id == id }
    }

    public func targets(ids: Set<String>) -> [SweepTarget] {
        targets.filter { ids.contains($0.id) }
    }

    /// Directory names the project walk must never descend into.
    public var prunedDirectoryNames: Set<String> {
        Set(targets.map(\.leadingComponent)).union([".git"])
    }

    // MARK: - Validation

    public enum Defect: Equatable, CustomStringConvertible {
        case duplicateID(String)
        case relativePathEscapes(String)
        case noMarkers(String)
        case sourceNotHTTPS(String)
        case protectedTier(String)

        public var description: String {
            switch self {
            case .duplicateID(let id): "Zduplikowany identyfikator: \(id)"
            case .relativePathEscapes(let id): "Ścieżka wychodzi poza projekt: \(id)"
            case .noMarkers(let id): "Brak plików rozpoznających projekt: \(id)"
            case .sourceNotHTTPS(let id): "Źródło nie jest adresem https: \(id)"
            case .protectedTier(let id): "Warstwa chroniona nie ma sensu dla sprzątania: \(id)"
            }
        }
    }

    /// Structural problems that make a target unsafe to act on. A defect is a bug in the
    /// catalog, so the app refuses to start rather than running with it.
    public func defects() -> [Defect] {
        var defects: [Defect] = []
        var seen = Set<String>()

        for target in targets {
            if !seen.insert(target.id).inserted { defects.append(.duplicateID(target.id)) }

            let components = target.relativePath.split(separator: "/").map(String.init)
            if target.relativePath.hasPrefix("/") || components.contains("..")
                || components.contains(".") || components.isEmpty
            {
                defects.append(.relativePathEscapes(target.id))
            }
            if target.markers.isEmpty || target.markers.contains(where: { $0.contains("/") }) {
                defects.append(.noMarkers(target.id))
            }
            if !target.source.hasPrefix("https://") {
                defects.append(.sourceNotHTTPS(target.id))
            }
            if target.tier == .protected {
                defects.append(.protectedTier(target.id))
            }
        }
        return defects
    }
}

// MARK: - Bundled catalog

extension SweepCatalog {

    public enum LoadError: Error, Equatable {
        case resourceMissing(String)
        case malformed(String)
        case empty
    }

    private struct Document: Decodable {
        let version: Int
        let sweeps: [SweepTarget]
    }

    public static func bundled() throws -> SweepCatalog {
        guard let url = Bundle.module.url(forResource: "sweeps", withExtension: "json") else {
            throw LoadError.resourceMissing("sweeps.json")
        }
        let document: Document
        do {
            document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
        } catch {
            throw LoadError.malformed("sweeps.json: \(error)")
        }
        guard !document.sweeps.isEmpty else { throw LoadError.empty }
        return SweepCatalog(targets: document.sweeps)
    }
}
