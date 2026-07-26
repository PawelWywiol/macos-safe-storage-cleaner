import Foundation

/// Paths the app refuses to act on, regardless of what any cleanup rule claims.
///
/// This is an assertion, not a preference: a rule that points into a denied path is a bug in
/// the rule, so the denylist is not editable from the UI and is checked again at execution time.
public struct Denylist: Sendable {

    /// Scanning and deleting need different containment semantics.
    ///
    /// Deleting `~/Library/Caches` would take `~/Library/Caches/…/LocalHistory` with it, so an
    /// ancestor of a protected path must be refused. Walking that same directory is harmless as
    /// long as the walk skips the protected subtree — and refusing ancestors during traversal
    /// would make one deep entry render its entire branch unscannable.
    public enum Mode: CaseIterable, Sendable {
        /// Blocks the denied path and everything under it.
        case traversal
        /// Additionally blocks every ancestor of the denied path.
        case deletion
    }

    public struct Entry: Sendable, Equatable, Codable {
        public let path: String
        public let reason: String

        public init(path: String, reason: String) {
            self.path = path
            self.reason = reason
        }
    }

    public let entries: [Entry]
    /// Entry paths pre-split into components. Entries may contain `*` in a component
    /// so that version-stamped directories (`AndroidStudio2025.3.2`) can be protected.
    private let patterns: [[String]]

    public init(entries: [Entry]) {
        self.entries = entries
        self.patterns = entries.map { FilePath.components($0.path) }
    }

    /// Returns the entry that blocks `path`, or nil when the path is permitted.
    public func violation(for path: String, mode: Mode) -> Entry? {
        let candidate = FilePath.components(path)
        for (index, pattern) in patterns.enumerated() {
            // The candidate is the denied path or lives underneath it.
            if FilePath.prefixMatches(candidate, pattern: pattern) { return entries[index] }
            // Deleting the candidate would take the denied path with it.
            if mode == .deletion, candidate.count < pattern.count,
                FilePath.prefixMatches(candidate, pattern: Array(pattern.prefix(candidate.count)))
            {
                return entries[index]
            }
        }
        return nil
    }

    public func violation(for url: URL, mode: Mode) -> Entry? {
        violation(for: url.path, mode: mode)
    }

    /// The subset of entries that could match something at or below `root`.
    ///
    /// A scan checks every file against the denylist, and the full list is long. For a root
    /// like `~/Library/Caches/typescript` no entry can ever match, so the scoped list is empty
    /// and the per-file check collapses to nothing. This turns a linear scan over ~90 patterns
    /// per file into a scan over the one or two that are actually relevant.
    ///
    /// Only valid for `.traversal`: deletion also considers ancestors, which are by definition
    /// outside the root.
    public func scopedToTraversal(under root: String) -> Denylist {
        let rootComponents = FilePath.components(root)
        let relevant = zip(entries, patterns).filter { _, pattern in
            // Compare only as deep as the shorter of the two. If they agree that far, either
            // the entry sits under the root or the root sits under the entry — both are
            // relevant. The root is always the literal side and the entry the glob side,
            // so a pattern like `AndroidStudio*` still matches a concrete version directory.
            let depth = min(pattern.count, rootComponents.count)
            return FilePath.prefixMatches(
                Array(rootComponents.prefix(depth)), pattern: Array(pattern.prefix(depth)))
        }
        return Denylist(entries: relevant.map(\.0))
    }
}

// MARK: - Bundled catalog

extension Denylist {

    public enum LoadError: Error, Equatable {
        case resourceMissing(String)
        case malformed(String)
        case empty
    }

    private struct Document: Decodable {
        let version: Int
        let entries: [Entry]
    }

    /// Loads `denylist.json` shipped inside the package.
    public static func bundled() throws -> Denylist {
        guard let url = Bundle.module.url(forResource: "denylist", withExtension: "json") else {
            throw LoadError.resourceMissing("denylist.json")
        }
        let document: Document
        do {
            document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
        } catch {
            throw LoadError.malformed("denylist.json: \(error)")
        }
        guard !document.entries.isEmpty else { throw LoadError.empty }
        return Denylist(entries: document.entries)
    }
}
