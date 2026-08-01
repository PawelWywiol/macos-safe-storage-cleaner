import Foundation

/// How much confidence the catalog has in a rule, and therefore how the UI presents it.
public enum Tier: String, Sendable, Codable, CaseIterable {
    /// Pure cache. Regenerates on its own, nothing is lost but time. Checked by default.
    case safe
    /// Regenerates, but at a cost worth stating: a large re-download, a slow rebuild, or a
    /// temporarily weakened protection. Never checked by default.
    case caveat
    /// Reported so the user can see where the space went, never offered for deletion.
    case protected
}

/// How a rule reclaims its space.
public struct RuleAction: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable {
        /// Delete the directory itself.
        case removeDirectory
        /// Delete everything inside, keep the directory. For caches an app expects to exist.
        case removeContents
        /// Run the tool's own cleanup command. Preferred wherever one exists.
        case command
        /// Measure and display only.
        case reportOnly
    }

    public let kind: Kind
    /// Filesystem path. May contain `*` in a single component for versioned directories.
    public let path: String?
    /// Candidate absolute paths to the executable, most specific first. The first one that
    /// exists and is executable wins.
    ///
    /// A list rather than a single path because these tools install through version managers:
    /// `pnpm` is a Volta shim here and a Homebrew binary elsewhere. PATH is deliberately not
    /// consulted — resolving through the environment is how a cleaner ends up running
    /// something the user did not install.
    public let bins: [String]?
    public let args: [String]?

    public init(kind: Kind, path: String? = nil, bins: [String]? = nil, args: [String]? = nil) {
        self.kind = kind
        self.path = path
        self.bins = bins
        self.args = args
    }

    /// The executable to run, or nil when none of the candidates is present.
    public var resolvedExecutable: String? {
        bins?.lazy
            .map(FilePath.lexical)
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// A read-only command that answers "can this rule's tool actually do the work right now".
///
/// Process presence is not enough for anything that talks to a daemon. Docker Desktop can be
/// open, `com.docker.backend` alive and the socket accepting connections while every API route
/// answers 500 because the engine inside the VM has not come up. Only asking the tool tells the
/// truth, so the catalog states the question and the answer is the exit status.
public struct ReadinessProbe: Sendable, Codable, Equatable {
    /// Defaults to the action's own `bins` — the probe almost always runs the same executable.
    public let bins: [String]?
    public let args: [String]
    /// Shown on the row when the probe fails. Written for someone who has not read a stack trace.
    public let unavailable: String

    public init(bins: [String]? = nil, args: [String], unavailable: String) {
        self.bins = bins
        self.args = args
        self.unavailable = unavailable
    }
}

/// One reclaimable thing, on one tool, with a citation.
public struct Rule: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    /// Grouping label in the UI — the app or tool a user would recognize.
    public let app: String
    /// What this rule removes, in the user's words.
    public let title: String
    public let tier: Tier
    /// Where to look to decide whether this rule applies at all. A rule whose detection path
    /// is absent is simply inactive: a tool that was never installed must never produce an error.
    public let detect: String
    public let action: RuleAction
    public let requiresQuit: [ProcessMatcher]
    /// Processes that must be running for this rule to work at all. The inverse of
    /// `requiresQuit`: a rule that asks a daemon to clean up after itself is useless while the
    /// daemon is down, and offering it anyway produces a failure the user cannot act on.
    public let requiresRunning: [ProcessMatcher]
    /// Asked only after `requiresRunning` passes: the cheap process check short-circuits the
    /// one that costs a process spawn.
    public let requiresReady: ReadinessProbe?
    public let minimumAgeInDays: Int?
    /// One sentence on what is lost and what it costs to get back.
    public let reclaims: String
    /// URL backing the safety claim. A rule without one does not belong in the catalog.
    public let source: String

    public init(
        id: String, app: String, title: String, tier: Tier, detect: String, action: RuleAction,
        requiresQuit: [ProcessMatcher] = [], requiresRunning: [ProcessMatcher] = [],
        requiresReady: ReadinessProbe? = nil,
        minimumAgeInDays: Int? = nil, reclaims: String, source: String
    ) {
        self.id = id
        self.app = app
        self.title = title
        self.tier = tier
        self.detect = detect
        self.action = action
        self.requiresQuit = requiresQuit
        self.requiresRunning = requiresRunning
        self.requiresReady = requiresReady
        self.minimumAgeInDays = minimumAgeInDays
        self.reclaims = reclaims
        self.source = source
    }

    private enum CodingKeys: String, CodingKey {
        case id, app, title, tier, detect, action, requiresQuit, requiresRunning, requiresReady
        case minimumAgeInDays, reclaims, source
    }

    /// Hand-written so `requiresQuit` and `minimumAgeInDays` may be omitted in JSON.
    /// Most rules need neither, and requiring an empty array in every entry invites the kind
    /// of copy-paste that puts the wrong bundle identifier on the wrong rule.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        app = try container.decode(String.self, forKey: .app)
        title = try container.decode(String.self, forKey: .title)
        tier = try container.decode(Tier.self, forKey: .tier)
        detect = try container.decode(String.self, forKey: .detect)
        action = try container.decode(RuleAction.self, forKey: .action)
        requiresQuit =
            try container.decodeIfPresent([ProcessMatcher].self, forKey: .requiresQuit) ?? []
        requiresRunning =
            try container.decodeIfPresent([ProcessMatcher].self, forKey: .requiresRunning) ?? []
        requiresReady = try container.decodeIfPresent(ReadinessProbe.self, forKey: .requiresReady)
        minimumAgeInDays = try container.decodeIfPresent(Int.self, forKey: .minimumAgeInDays)
        reclaims = try container.decode(String.self, forKey: .reclaims)
        source = try container.decode(String.self, forKey: .source)
    }

    /// Paths this rule would touch, expanded against the filesystem. Empty when the tool is
    /// not installed on this machine.
    public var targetPaths: [String] {
        guard let path = action.path else { return [] }
        return FilePath.expandGlob(path)
    }

    public var isReportOnly: Bool { action.kind == .reportOnly || tier == .protected }

    /// The probe resolved against this machine, or nil when the rule has none or the executable
    /// is absent. A missing executable is not a failed probe: the rule simply cannot run, which
    /// `resolvedExecutable` already reports.
    public var resolvedProbe: (executable: String, args: [String], unavailable: String)? {
        guard let probe = requiresReady else { return nil }
        let candidates = probe.bins ?? action.bins ?? []
        guard
            let executable = candidates.lazy
                .map(FilePath.lexical)
                .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        else { return nil }
        return (executable, probe.args, probe.unavailable)
    }
}
