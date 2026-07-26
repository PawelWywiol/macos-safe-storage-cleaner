import Foundation

/// The shipped set of cleanup rules, validated before anything is allowed to use it.
public struct RuleCatalog: Sendable {

    public let version: Int
    public let rules: [Rule]

    public init(version: Int, rules: [Rule]) {
        self.version = version
        self.rules = rules
    }

    public enum LoadError: Error, Equatable {
        case resourceMissing(String)
        case malformed(String)
        case empty
    }

    /// A defect in the shipped catalog. These are programming errors, surfaced as test
    /// failures rather than runtime warnings — a rule that trips one must not ship.
    public enum Defect: Error, Equatable, CustomStringConvertible {
        case duplicateIdentifier(String)
        case missingSource(ruleID: String)
        case missingPath(ruleID: String)
        case missingExecutable(ruleID: String)
        case relativeExecutable(ruleID: String, bin: String)
        case shellExecutable(ruleID: String, bin: String)
        case intersectsDenylist(ruleID: String, path: String, reason: String)

        public var description: String {
            switch self {
            case .duplicateIdentifier(let id):
                "duplicate rule id '\(id)'"
            case .missingSource(let id):
                "rule '\(id)' has no source URL"
            case .missingPath(let id):
                "rule '\(id)' has a path action but no path"
            case .missingExecutable(let id):
                "rule '\(id)' has a command action but no bin"
            case .relativeExecutable(let id, let bin):
                "rule '\(id)' uses a non-absolute executable '\(bin)'"
            case .shellExecutable(let id, let bin):
                "rule '\(id)' shells out via '\(bin)'"
            case .intersectsDenylist(let id, let path, let reason):
                "rule '\(id)' targets protected path '\(path)' (\(reason))"
            }
        }
    }

    private struct Document: Decodable {
        let version: Int
        let rules: [Rule]
    }

    public static func bundled() throws -> RuleCatalog {
        guard let url = Bundle.module.url(forResource: "rules", withExtension: "json") else {
            throw LoadError.resourceMissing("rules.json")
        }
        let document: Document
        do {
            document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
        } catch {
            throw LoadError.malformed("rules.json: \(error)")
        }
        guard !document.rules.isEmpty else { throw LoadError.empty }
        return RuleCatalog(version: document.version, rules: document.rules)
    }

    /// Rules whose detection path exists on this machine. Everything else is inactive,
    /// which is how an uninstalled tool produces nothing instead of an error.
    public func activeRules() -> [Rule] {
        rules.filter { !FilePath.expandGlob($0.detect).isEmpty }
    }

    public func rules(in tier: Tier) -> [Rule] {
        rules.filter { $0.tier == tier }
    }

    /// Every way this catalog could be wrong. An empty result is the only acceptable state.
    ///
    /// Note this validates the *declared* paths, including glob patterns that match nothing
    /// on this machine — a rule must be safe on every Mac, not just the one it was written on.
    public func defects(against denylist: Denylist) -> [Defect] {
        var defects: [Defect] = []
        var seenIdentifiers = Set<String>()

        for rule in rules {
            if !seenIdentifiers.insert(rule.id).inserted {
                defects.append(.duplicateIdentifier(rule.id))
            }
            if URL(string: rule.source)?.scheme?.hasPrefix("http") != true {
                defects.append(.missingSource(ruleID: rule.id))
            }

            switch rule.action.kind {
            case .command:
                guard let bins = rule.action.bins, !bins.isEmpty else {
                    defects.append(.missingExecutable(ruleID: rule.id))
                    continue
                }
                for bin in bins {
                    if !FilePath.lexical(bin).hasPrefix("/") {
                        defects.append(.relativeExecutable(ruleID: rule.id, bin: bin))
                    }
                    if Self.shells.contains((bin as NSString).lastPathComponent) {
                        defects.append(.shellExecutable(ruleID: rule.id, bin: bin))
                    }
                }

            case .reportOnly:
                // Report-only rules exist precisely to show what is on the denylist,
                // so pointing at a protected path is their job, not a defect.
                if rule.action.path?.isEmpty ?? true {
                    defects.append(.missingPath(ruleID: rule.id))
                }

            case .removeDirectory, .removeContents:
                guard let path = rule.action.path, !path.isEmpty else {
                    defects.append(.missingPath(ruleID: rule.id))
                    continue
                }
                if let violation = denylist.violation(for: path, mode: .deletion) {
                    defects.append(
                        .intersectsDenylist(
                            ruleID: rule.id, path: path, reason: violation.reason))
                }
            }
        }
        return defects
    }

    private static let shells: Set<String> = [
        "sh", "bash", "zsh", "csh", "tcsh", "ksh", "fish", "env", "open", "osascript",
    ]
}
