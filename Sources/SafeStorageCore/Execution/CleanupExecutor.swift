import Foundation

/// What happened to one rule during a cleanup run.
public struct CleanupOutcome: Sendable {
    public enum Result: Sendable, Equatable {
        /// Items moved to the Trash, keyed by original path.
        case trashed(movedItems: [String: String])
        case commandSucceeded(output: String)
        /// Refused by a guard. Not an error — this is the system working.
        case refused(reason: String)
        case failed(reason: String)
        /// Dry run: what would have happened.
        case wouldHaveActed(description: String)
    }

    public let ruleID: String
    public let ruleTitle: String
    public let result: Result
    /// What the scan expected to reclaim, for reconciling against the measured delta.
    public let expectedBytes: Int64

    public var succeeded: Bool {
        switch result {
        case .trashed, .commandSucceeded, .wouldHaveActed: true
        case .refused, .failed: false
        }
    }
}

public struct CleanupReport: Sendable {
    public let outcomes: [CleanupOutcome]
    /// Change in real free space, measured before and after. This is the honest number:
    /// the scan's estimate is an upper bound because APFS clones share blocks invisibly.
    public let measuredFreedBytes: Int64
    /// What the scan predicted. Shown next to the measured figure when they disagree.
    public let expectedBytes: Int64
    /// Original path to Trash location, for undo. Valid until the Trash is emptied.
    public let undoMap: [String: String]
    public let wasDryRun: Bool

    /// Bytes moved to the Trash. Deliberately separate from `measuredFreedBytes`: the Trash sits
    /// on the same volume, so trashing 400 MB frees nothing until the user empties it. Reporting
    /// only the measured delta after a successful cleanup would read as "nothing happened".
    public var trashedBytes: Int64 {
        outcomes.reduce(0) { total, outcome in
            if case .trashed = outcome.result { return total + outcome.expectedBytes }
            return total
        }
    }

    public var refusals: [CleanupOutcome] {
        outcomes.filter { if case .refused = $0.result { true } else { false } }
    }
    public var failures: [CleanupOutcome] {
        outcomes.filter { if case .failed = $0.result { true } else { false } }
    }
}

/// Carries out a cleanup the user has approved.
///
/// Every guard from the scan is re-run here, immediately before acting. The scan may be
/// minutes old and the user may have launched Chrome in between; a stale verdict is exactly
/// how a cleaner corrupts a live database.
public struct CleanupExecutor: Sendable {

    private let denylist: Denylist
    private let firmlinks: FirmlinkBoundaries
    private let processGuard: ProcessGuard
    private let remover: ItemRemover
    private let commandRunner: CommandExecuting
    private let dryRun: Bool

    public init(
        denylist: Denylist,
        firmlinks: FirmlinkBoundaries = .system(),
        processGuard: ProcessGuard = ProcessGuard(inspector: SystemProcessInspector()),
        remover: ItemRemover = TrashRemover(),
        commandRunner: CommandExecuting = SystemCommandRunner(),
        dryRun: Bool = false
    ) {
        self.denylist = denylist
        self.firmlinks = firmlinks
        self.processGuard = processGuard
        self.remover = remover
        self.commandRunner = commandRunner
        self.dryRun = dryRun
    }

    public func execute(_ findings: [Finding]) -> CleanupReport {
        let before = try? VolumeStats.current()

        var outcomes: [CleanupOutcome] = []
        var undoMap: [String: String] = [:]

        for finding in findings {
            let outcome = perform(finding)
            if case .trashed(let moved) = outcome.result {
                undoMap.merge(moved) { current, _ in current }
            }
            outcomes.append(outcome)
        }

        let after = try? VolumeStats.current()
        var freed: Int64 = 0
        if let before, let after {
            freed = max(0, after.availableNow - before.availableNow)
        }

        return CleanupReport(
            outcomes: outcomes,
            measuredFreedBytes: freed,
            expectedBytes: findings.reduce(0) { $0 + $1.reclaimableBytes },
            undoMap: undoMap,
            wasDryRun: dryRun
        )
    }

    /// Moves previously trashed items back where they came from.
    public func undo(_ undoMap: [String: String]) -> [String: String] {
        var failures: [String: String] = [:]
        for (original, trashed) in undoMap {
            do {
                try FileManager.default.moveItem(
                    at: URL(fileURLWithPath: trashed), to: URL(fileURLWithPath: original))
            } catch {
                failures[original] = error.localizedDescription
            }
        }
        return failures
    }

    // MARK: - Per-rule execution

    private func perform(_ finding: Finding) -> CleanupOutcome {
        let rule = finding.rule

        func outcome(_ result: CleanupOutcome.Result) -> CleanupOutcome {
            CleanupOutcome(
                ruleID: rule.id, ruleTitle: rule.title, result: result,
                expectedBytes: finding.reclaimableBytes)
        }

        guard !rule.isReportOnly else {
            return outcome(.refused(reason: "Reguła jest tylko informacyjna"))
        }

        // Re-checked now, not trusted from the scan.
        let blockers = processGuard.blockers(among: rule.requiresQuit)
        guard blockers.isEmpty else {
            return outcome(
                .refused(reason: "Działa: \(blockers.map(\.displayName).joined(separator: ", "))"))
        }

        switch rule.action.kind {
        case .reportOnly:
            return outcome(.refused(reason: "Reguła jest tylko informacyjna"))

        case .command:
            guard let executable = rule.action.resolvedExecutable else {
                return outcome(.refused(reason: "Nie znaleziono programu do uruchomienia"))
            }
            let arguments = rule.action.args ?? []
            if dryRun {
                return outcome(
                    .wouldHaveActed(
                        description: "\(executable) \(arguments.joined(separator: " "))"))
            }
            do {
                let result = try commandRunner.run(
                    executable: executable, arguments: arguments,
                    timeout: SystemCommandRunner.defaultTimeout)
                return result.succeeded
                    ? outcome(.commandSucceeded(output: result.standardOutput))
                    : outcome(
                        .failed(
                            reason: "kod \(result.exitCode): \(result.standardError.prefix(200))"))
            } catch {
                return outcome(.failed(reason: "\(error)"))
            }

        case .removeDirectory:
            return removeItems(finding.paths.map(URL.init(fileURLWithPath:)), outcome: outcome)

        case .removeContents:
            var children: [URL] = []
            for path in finding.paths {
                let url = URL(fileURLWithPath: path)
                let contents =
                    (try? FileManager.default.contentsOfDirectory(
                        at: url, includingPropertiesForKeys: nil,
                        options: [.skipsSubdirectoryDescendants])) ?? []
                children.append(contentsOf: contents)
            }
            guard !children.isEmpty else {
                return outcome(.refused(reason: "Katalog jest już pusty"))
            }
            return removeItems(children, outcome: outcome)
        }
    }

    private func removeItems(
        _ urls: [URL], outcome: (CleanupOutcome.Result) -> CleanupOutcome
    ) -> CleanupOutcome {
        var moved: [String: String] = [:]
        var failures: [String] = []

        for url in urls {
            // Gone since the scan, or never there at all. Either way there is nothing to do
            // and nothing has gone wrong — an uninstalled tool must not produce an error.
            guard FilePath.existsWithoutFollowingLinks(FilePath.lexical(url.path)) else { continue }

            // Deletion mode: refuses ancestors of protected paths as well, so removing a
            // parent can never take a protected child with it.
            if let violation = denylist.violation(for: url.path, mode: .deletion) {
                return outcome(.refused(reason: "Chroniona ścieżka: \(violation.reason)"))
            }
            guard
                let itemGuard = try? PathGuard(
                    root: url.deletingLastPathComponent(), denylist: denylist,
                    firmlinks: firmlinks)
            else {
                failures.append("\(url.lastPathComponent): nie można zweryfikować katalogu")
                continue
            }
            if let rejection = itemGuard.check(url, mode: .deletion) {
                // A path that vanished between the scan and now is not a failure.
                if rejection == .notFound { continue }
                return outcome(.refused(reason: "Odrzucone przez zabezpieczenia: \(rejection)"))
            }

            if dryRun {
                moved[url.path] = "(dry run)"
                continue
            }
            do {
                moved[url.path] = try remover.trash(url).path
            } catch {
                failures.append("\(url.lastPathComponent): \(error)")
            }
        }

        if dryRun {
            return outcome(
                .wouldHaveActed(description: "do Kosza: \(moved.count) pozycji"))
        }
        if moved.isEmpty && !failures.isEmpty {
            return outcome(.failed(reason: failures.joined(separator: "; ")))
        }
        return outcome(.trashed(movedItems: moved))
    }
}
