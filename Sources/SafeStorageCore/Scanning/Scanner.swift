import Foundation

/// What one rule found on this machine.
public struct Finding: Sendable, Identifiable {
    public let rule: Rule
    /// Paths that exist right now, after glob expansion.
    public let paths: [String]
    public let measurement: DirectoryMeasurer.Measurement
    /// Processes that must be quit before this rule may run. Non-empty means the row is
    /// disabled, not merely warned about.
    public let blockers: [ProcessMatcher]
    /// False when everything in scope is younger than the age gate.
    public let passesAgeGate: Bool

    public var id: String { rule.id }

    /// Upper bound on what deleting this would free. An upper bound rather than a figure
    /// because APFS clones share blocks and no public API reveals that sharing.
    public var reclaimableBytes: Int64 { measurement.allocatedSize }

    /// Whether the user may act on this finding right now.
    public var isActionable: Bool {
        !rule.isReportOnly && blockers.isEmpty && passesAgeGate && reclaimableBytes > 0
    }

    /// Why the finding cannot be acted on, in one phrase, or nil when it can.
    public var blockedReason: String? {
        if rule.isReportOnly { return nil }
        if let first = blockers.first {
            return blockers.count == 1
                ? "Zamknij \(first.displayName)"
                : "Zamknij: \(blockers.map(\.displayName).joined(separator: ", "))"
        }
        if !passesAgeGate {
            // Must match the gate that actually ran. Most rules use the short quiet period, and
            // reporting those as "in recent days" tells the user to wait days for a 10-minute wait.
            guard let days = rule.minimumAgeInDays, days > 0 else {
                return "Zapisywane przed chwilą"
            }
            return "Używane w ostatnich \(days) dniach"
        }
        return nil
    }
}

/// Findings for one application, which is how a user thinks about their disk.
public struct FindingGroup: Sendable, Identifiable {
    public let app: String
    public let findings: [Finding]

    public var id: String { app }
    public var reclaimableBytes: Int64 {
        findings.filter(\.isActionable).reduce(0) { $0 + $1.reclaimableBytes }
    }
    public var totalMeasuredBytes: Int64 {
        findings.reduce(0) { $0 + $1.reclaimableBytes }
    }
}

public struct ScanResult: Sendable {
    public let volume: VolumeStats
    public let groups: [FindingGroup]
    public let duration: TimeInterval

    /// What the user could reclaim by accepting every safe, unblocked finding.
    public var safeReclaimableBytes: Int64 {
        findings(in: .safe).filter(\.isActionable).reduce(0) { $0 + $1.reclaimableBytes }
    }

    public func findings(in tier: Tier) -> [Finding] {
        groups.flatMap(\.findings).filter { $0.rule.tier == tier }
    }

    public var allFindings: [Finding] { groups.flatMap(\.findings) }
}

/// Walks every active rule and reports what it found. Read-only: nothing here deletes.
public struct Scanner: Sendable {

    private let catalog: RuleCatalog
    private let denylist: Denylist
    private let firmlinks: FirmlinkBoundaries
    private let processGuard: ProcessGuard
    private let ageGate: AgeGate
    private let measurer = DirectoryMeasurer()

    /// Scanning is I/O bound, so a handful of parallel walks saturates the disk without
    /// occupying the whole machine. Capped well below the core count on purpose.
    static var concurrencyLimit: Int {
        max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 4))
    }

    public init(
        catalog: RuleCatalog,
        denylist: Denylist,
        firmlinks: FirmlinkBoundaries = .system(),
        processGuard: ProcessGuard = ProcessGuard(inspector: SystemProcessInspector()),
        ageGate: AgeGate = AgeGate()
    ) {
        self.catalog = catalog
        self.denylist = denylist
        self.firmlinks = firmlinks
        self.processGuard = processGuard
        self.ageGate = ageGate
    }

    public func scan(now: Date = Date()) async -> ScanResult {
        let started = Date()
        let volume =
            (try? VolumeStats.current())
            ?? VolumeStats(
                total: 0, availableForImportantUsage: 0, availableNow: 0)

        let active = catalog.activeRules()
        var findings: [Finding] = []

        // Bounded concurrency, not one task per rule. Utility priority alone still let the
        // scan saturate several cores at once, which is the wrong behaviour for something
        // that runs unattended every few hours. This keeps a few walks in flight — enough to
        // stay I/O bound — while leaving the machine to whatever the user is actually doing.
        let limit = Self.concurrencyLimit
        await withTaskGroup(of: Finding?.self) { group in
            var index = 0
            while index < min(limit, active.count) {
                let rule = active[index]
                group.addTask(priority: .utility) { self.evaluate(rule, now: now) }
                index += 1
            }
            while let finding = await group.next() {
                if let finding { findings.append(finding) }
                if index < active.count {
                    let rule = active[index]
                    group.addTask(priority: .utility) { self.evaluate(rule, now: now) }
                    index += 1
                }
            }
        }

        return ScanResult(
            volume: volume,
            groups: Self.group(findings),
            duration: Date().timeIntervalSince(started)
        )
    }

    private func evaluate(_ rule: Rule, now: Date) -> Finding? {
        // A command rule has no path of its own, so it is measured at its detection point.
        let measurePattern = rule.action.path ?? rule.detect
        let paths = FilePath.expandGlob(measurePattern)
        guard !paths.isEmpty else { return nil }

        // Report-only rules exist to show how much space the protected paths take, so they
        // measure with the denylist lifted. Measuring is read-only; the rule still cannot
        // delete anything, because its action kind forbids it.
        let measurementDenylist = rule.isReportOnly ? Denylist(entries: []) : denylist

        var total = DirectoryMeasurer.Measurement()
        for path in paths {
            let url = URL(fileURLWithPath: path)
            guard
                let pathGuard = try? PathGuard(
                    root: url, denylist: measurementDenylist, firmlinks: firmlinks)
            else { continue }
            let measurement = measurer.measure(root: url, pathGuard: pathGuard)
            Self.merge(measurement, into: &total)
        }

        let minimumAge = rule.minimumAgeInDays.map(AgeGate.init(minimumAgeInDays:)) ?? ageGate
        return Finding(
            rule: rule,
            paths: paths,
            measurement: total,
            blockers: processGuard.blockers(among: rule.requiresQuit),
            passesAgeGate: total.isEmpty
                || minimumAge.permits(modifiedAt: total.newestModification, now: now)
        )
    }

    private static func merge(
        _ source: DirectoryMeasurer.Measurement, into target: inout DirectoryMeasurer.Measurement
    ) {
        target.allocatedSize += source.allocatedSize
        target.logicalSize += source.logicalSize
        target.fileCount += source.fileCount
        target.directoryCount += source.directoryCount
        target.containsMultiLinkedFiles =
            target.containsMultiLinkedFiles || source.containsMultiLinkedFiles
        for (reason, count) in source.refusals {
            target.refusals[reason, default: 0] += count
        }
        if let candidate = source.newestModification,
            candidate > (target.newestModification ?? .distantPast)
        {
            target.newestModification = candidate
        }
    }

    private static func group(_ findings: [Finding]) -> [FindingGroup] {
        Dictionary(grouping: findings, by: \.rule.app)
            .map {
                FindingGroup(app: $0.key, findings: $0.value.sorted { $0.rule.id < $1.rule.id })
            }
            .sorted { $0.totalMeasuredBytes > $1.totalMeasuredBytes }
    }
}
