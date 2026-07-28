import Foundation

/// A named set of things the user wants cleaned together.
///
/// A profile is a saved selection, never a new permission: it can only name rules that exist in
/// the catalog and folders that pass `ProjectRoot`. Every guard still runs when it is executed.
public struct CleanupProfile: Sendable, Codable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    /// Rule identifiers from the bundled catalog.
    public var ruleIDs: Set<String>
    /// Folders the user nominated as holding their projects.
    public var projectRoots: [String]
    /// Which build artifacts to sweep from those folders.
    public var sweepIDs: Set<String>
    /// Leaves alone anything touched within this many days. Zero disables the check.
    public var minimumProjectAgeInDays: Int

    public init(
        id: UUID = UUID(),
        name: String,
        ruleIDs: Set<String> = [],
        projectRoots: [String] = [],
        sweepIDs: Set<String> = [],
        minimumProjectAgeInDays: Int = 0
    ) {
        self.id = id
        self.name = name
        self.ruleIDs = ruleIDs
        self.projectRoots = projectRoots
        self.sweepIDs = sweepIDs
        self.minimumProjectAgeInDays = minimumProjectAgeInDays
    }

    public var isEmpty: Bool {
        ruleIDs.isEmpty && (projectRoots.isEmpty || sweepIDs.isEmpty)
    }

    /// Drops anything the current catalogs no longer contain. A rule that disappeared between
    /// releases must not silently become "some other rule with the same position".
    public func validated(
        ruleIDs known: Set<String>, sweepIDs knownSweeps: Set<String>
    )
        -> CleanupProfile
    {
        var copy = self
        copy.ruleIDs = ruleIDs.intersection(known)
        copy.sweepIDs = sweepIDs.intersection(knownSweeps)
        copy.minimumProjectAgeInDays = max(0, min(365, minimumProjectAgeInDays))
        copy.projectRoots = projectRoots.map(FilePath.lexical).reduce(into: []) {
            if !$0.contains($1) { $0.append($1) }
        }
        return copy
    }
}

/// Reads and writes the profile list. Plain JSON in Application Support — the file is the user's
/// own configuration and there is nothing secret in it.
public struct ProfileStore: Sendable {

    public let url: URL

    public init(url: URL? = nil) {
        self.url = url ?? Self.defaultURL()
    }

    public static func defaultURL() -> URL {
        // Redirectable so a capture or an integration run works against a throwaway file rather
        // than the one the user's own app is reading.
        if let override = ProcessInfo.processInfo.environment["SAFE_STORAGE_PROFILES"] {
            return URL(fileURLWithPath: override)
        }
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return
            base
            .appendingPathComponent("SafeStorageCleaner", isDirectory: true)
            .appendingPathComponent("profiles.json")
    }

    private struct Document: Codable {
        var version: Int
        var profiles: [CleanupProfile]
    }

    /// Missing or unreadable file yields an empty list rather than an error: a first run and a
    /// corrupted file should both leave the user with a working app.
    public func load(knownRuleIDs: Set<String>, knownSweepIDs: Set<String>) -> [CleanupProfile] {
        guard let data = try? Data(contentsOf: url),
            let document = try? JSONDecoder().decode(Document.self, from: data)
        else { return [] }
        return document.profiles.map {
            $0.validated(ruleIDs: knownRuleIDs, sweepIDs: knownSweepIDs)
        }
    }

    public func save(_ profiles: [CleanupProfile]) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(Document(version: 1, profiles: profiles)).write(
            to: url, options: .atomic)
    }
}
