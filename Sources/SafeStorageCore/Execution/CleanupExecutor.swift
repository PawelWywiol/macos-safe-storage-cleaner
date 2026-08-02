import Foundation

/// What happened to one rule during a cleanup run.
public struct CleanupOutcome: Sendable {
    public enum Result: Sendable, Equatable {
        /// Items moved to the Trash, keyed by original path.
        case trashed(movedItems: [String: String])
        /// Items deleted outright, by explicit request. Separate from `trashed` on purpose:
        /// there is no undo map to offer and the report must not imply there is one.
        case deleted(items: [String])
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
        case .trashed, .deleted, .commandSucceeded, .wouldHaveActed: true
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

    /// Bytes deleted outright. Unlike `trashedBytes` this is space actually gone, so it needs no
    /// "empty the Trash first" caveat — and no undo button.
    public var deletedBytes: Int64 {
        outcomes.reduce(0) { total, outcome in
            if case .deleted = outcome.result { return total + outcome.expectedBytes }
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
    /// Overridable only so tests can act on a fixture tree outside the real home directory.
    private let home: String

    /// Said the same way everywhere, because the user needs to recognise it as their own doing
    /// rather than a failure.
    public static let cancelledReason = "Zatrzymane przez użytkownika"

    public init(
        denylist: Denylist,
        firmlinks: FirmlinkBoundaries = .system(),
        processGuard: ProcessGuard = ProcessGuard(inspector: SystemProcessInspector()),
        remover: ItemRemover = TrashRemover(),
        commandRunner: CommandExecuting = SystemCommandRunner(),
        dryRun: Bool = false,
        home: String = NSHomeDirectory()
    ) {
        self.denylist = denylist
        self.firmlinks = firmlinks
        self.processGuard = processGuard
        self.remover = remover
        self.commandRunner = commandRunner
        self.dryRun = dryRun
        self.home = home
    }

    public func execute(_ findings: [Finding], sweeps: [SweepInstruction] = []) -> CleanupReport {
        let before = try? VolumeStats.current()

        var outcomes: [CleanupOutcome] = []
        var undoMap: [String: String] = [:]

        func record(_ outcome: CleanupOutcome) {
            if case .trashed(let moved) = outcome.result {
                undoMap.merge(moved) { current, _ in current }
            }
            outcomes.append(outcome)
        }

        for finding in findings { record(perform(finding)) }
        for sweep in sweeps { record(perform(sweep)) }

        let after = try? VolumeStats.current()
        var freed: Int64 = 0
        if let before, let after {
            freed = max(0, after.availableNow - before.availableNow)
        }

        return CleanupReport(
            outcomes: outcomes,
            measuredFreedBytes: freed,
            expectedBytes: findings.reduce(0) { $0 + $1.reclaimableBytes }
                + sweeps.reduce(0) { $0 + $1.candidate.reclaimableBytes },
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

    // MARK: - Per-sweep execution

    /// Everything the sweep established at scan time is established again here, from scratch.
    /// The project may have been moved onto a symlinked path, the marker file may be gone, the
    /// artifact may have been replaced by something else — and the scan result carries none of
    /// that. Re-deriving the verdict from the filesystem is the only version that is true now.
    /// One sweep, on its own. Public so a queue can run items singly and off the main actor
    /// instead of holding the UI for the length of a whole batch.
    public func perform(_ sweep: SweepInstruction) -> CleanupOutcome {
        let candidate = sweep.candidate
        let target = sweep.target

        func outcome(_ result: CleanupOutcome.Result) -> CleanupOutcome {
            CleanupOutcome(
                ruleID: "sweep:\(target.id)",
                ruleTitle: "\(target.label) — \(candidate.projectName)",
                result: result,
                expectedBytes: candidate.reclaimableBytes)
        }

        let project = FilePath.lexical(candidate.projectPath)
        let path = FilePath.lexical(candidate.path)

        if let rejection = ProjectRoot.rejection(
            for: project, denylist: denylist, firmlinks: firmlinks, home: home)
        {
            return outcome(.refused(reason: "\(rejection)"))
        }
        // The artifact must still be exactly where the target says it belongs relative to the
        // project. Anything else means the candidate no longer describes what is on disk.
        guard path == project + "/" + target.relativePath else {
            return outcome(.refused(reason: "Ścieżka nie zgadza się z regułą sprzątania"))
        }
        guard
            target.markers.contains(where: {
                FilePath.existsWithoutFollowingLinks(project + "/" + $0)
            })
        else {
            return outcome(.refused(reason: "To już nie wygląda na projekt \(target.ecosystem)"))
        }
        guard FilePath.existsWithoutFollowingLinks(path) else {
            return outcome(.refused(reason: "Nic tu już nie ma"))
        }

        guard
            let itemGuard = try? PathGuard(
                root: URL(fileURLWithPath: project), denylist: denylist, firmlinks: firmlinks)
        else {
            return outcome(.refused(reason: "Nie można zweryfikować folderu projektu"))
        }
        return removeItems([URL(fileURLWithPath: path)], guardedBy: itemGuard, outcome: outcome)
    }

    // MARK: - Per-rule execution

    public func perform(_ finding: Finding) -> CleanupOutcome {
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
        // The user may have quit the daemon between the scan and pressing the button, and a
        // refusal that names it beats a command failing with a socket error.
        let missing = processGuard.missing(among: rule.requiresRunning)
        guard missing.isEmpty else {
            return outcome(
                .refused(
                    reason: "Nie działa: \(missing.map(\.displayName).joined(separator: ", "))"))
        }
        // Being open is not being ready. Asking the tool is the only check that cannot be fooled
        // by a daemon whose socket answers while the engine behind it does not.
        if let probe = rule.resolvedProbe, !dryRun {
            let answer = try? commandRunner.run(
                executable: probe.executable, arguments: probe.args,
                timeout: Scanner.probeTimeout)
            guard answer?.succeeded == true else {
                return outcome(.refused(reason: probe.unavailable))
            }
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
            } catch SystemCommandRunner.Failure.cancelled {
                return outcome(.refused(reason: Self.cancelledReason))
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

    /// `guardedBy` lets a caller that already knows the enclosing root reuse it. Without one,
    /// each item is guarded against its own parent directory, which is the right root for a
    /// catalog rule but too narrow for a sweep, where the project is the root.
    private func removeItems(
        _ urls: [URL],
        guardedBy sharedGuard: PathGuard? = nil,
        outcome: (CleanupOutcome.Result) -> CleanupOutcome
    ) -> CleanupOutcome {
        var moved: [String: String] = [:]
        var failures: [String] = []

        for url in urls {
            // Between items is the only safe place to stop: each move is atomic, so a queue item
            // interrupted here leaves a partially cleaned directory and nothing half-moved.
            if Task.isCancelled { break }

            // Gone since the scan, or never there at all. Either way there is nothing to do
            // and nothing has gone wrong — an uninstalled tool must not produce an error.
            guard FilePath.existsWithoutFollowingLinks(FilePath.lexical(url.path)) else { continue }

            // Deletion mode: refuses ancestors of protected paths as well, so removing a
            // parent can never take a protected child with it.
            if let violation = denylist.violation(for: url.path, mode: .deletion) {
                return outcome(.refused(reason: "Chroniona ścieżka: \(violation.reason)"))
            }
            guard
                let itemGuard = sharedGuard
                    ?? (try? PathGuard(
                        root: url.deletingLastPathComponent(), denylist: denylist,
                        firmlinks: firmlinks))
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
        if moved.isEmpty && Task.isCancelled {
            return outcome(.refused(reason: Self.cancelledReason))
        }
        return remover.isPermanent
            ? outcome(.deleted(items: moved.keys.sorted()))
            : outcome(.trashed(movedItems: moved))
    }
}
