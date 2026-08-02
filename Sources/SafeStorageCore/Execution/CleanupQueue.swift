import Foundation
import Observation

/// Runs approved cleanups one at a time, off the main actor.
///
/// Batch execution used to run inline on the main actor and froze the whole app for as long as
/// the slowest tool took — five minutes in one measured run, most of it a single `uv cache prune`
/// waiting on a lock it never got. Work that can block for minutes cannot share a thread with the
/// window that is supposed to report it.
///
/// One item at a time on purpose, not a pool: these are package managers pruning shared caches,
/// and two of them racing on the same store is how a cleaner corrupts one.
@MainActor
@Observable
public final class CleanupQueue {

    public enum Work: Sendable {
        case rule(Finding)
        case sweep(SweepInstruction)

        var title: String {
            switch self {
            case .rule(let finding): finding.rule.title
            case .sweep(let instruction):
                "\(instruction.candidate.projectName) / \(instruction.target.label)"
            }
        }

        var expectedBytes: Int64 {
            switch self {
            case .rule(let finding): finding.reclaimableBytes
            case .sweep(let instruction): instruction.candidate.reclaimableBytes
            }
        }
    }

    public struct Item: Identifiable, Sendable {
        public enum State: Sendable, Equatable {
            case waiting
            case running
            case done(CleanupOutcome.Result)
        }

        public let id = UUID()
        public let title: String
        /// How the work will be carried out, in one line — the command or the path.
        public let method: String
        public let expectedBytes: Int64
        public fileprivate(set) var state: State = .waiting

        let work: Work

        public var isWaiting: Bool { state == .waiting }
    }

    public private(set) var items: [Item] = []
    /// Set by the user. Takes effect after the running item finishes: a package manager killed
    /// halfway through pruning its own store is exactly the damage this app exists to avoid.
    public private(set) var isPaused = false
    public private(set) var isRunning = false

    /// Called once the queue empties, with everything that happened since it last stood idle.
    public var onDrained: ((CleanupReport) -> Void)?

    private let executor: CleanupExecutor
    private let log: ActivityLog
    private var outcomes: [CleanupOutcome] = []
    private var undoMap: [String: String] = [:]
    private var expectedTotal: Int64 = 0
    private var freeSpaceAtStart: Int64?

    public init(executor: CleanupExecutor, log: ActivityLog) {
        self.executor = executor
        self.log = log
    }

    public var waitingCount: Int { items.filter(\.isWaiting).count }
    public var isBusy: Bool { isRunning || waitingCount > 0 }
    public var remainingBytes: Int64 {
        items.filter { $0.state == .waiting || $0.state == .running }
            .reduce(0) { $0 + $1.expectedBytes }
    }

    // MARK: - Queueing

    public func enqueue(_ work: [Work], label: String) {
        guard !work.isEmpty else { return }

        if !isBusy { startBatch() }
        for unit in work {
            items.append(
                Item(
                    title: unit.title, method: Self.method(for: unit),
                    expectedBytes: unit.expectedBytes, work: unit))
        }
        expectedTotal += work.reduce(0) { $0 + $1.expectedBytes }

        log.info(
            "Kolejka — \(label): dodano "
                + Format.count(work.count, "pozycję", "pozycje", "pozycji"))
        for unit in work { log.info("  → \(unit.title): \(Self.method(for: unit))") }

        pump()
    }

    public func pause() {
        guard !isPaused else { return }
        isPaused = true
        log.warning("Kolejka zatrzymana — \(waitingCount) oczekujących")
    }

    public func resume() {
        guard isPaused else { return }
        isPaused = false
        log.info("Kolejka wznowiona")
        pump()
    }

    /// Only a waiting item can be dropped. The running one is already talking to a package
    /// manager, and there is no safe moment to interrupt that from here.
    public func remove(_ id: Item.ID) {
        guard let index = items.firstIndex(where: { $0.id == id && $0.isWaiting }) else { return }
        let removed = items.remove(at: index)
        expectedTotal -= removed.expectedBytes
        log.info("Usunięto z kolejki: \(removed.title)")
        finishIfDrained()
    }

    public func removeAllWaiting() {
        let dropped = items.filter(\.isWaiting)
        guard !dropped.isEmpty else { return }
        items.removeAll(where: \.isWaiting)
        expectedTotal -= dropped.reduce(0) { $0 + $1.expectedBytes }
        log.info(
            "Wyczyszczono kolejkę: "
                + Format.count(dropped.count, "pozycja", "pozycje", "pozycji"))
        finishIfDrained()
    }

    /// Clears finished rows so the tab shows what is left to do, not a history — that is what
    /// the log is for.
    public func clearFinished() {
        items.removeAll { if case .done = $0.state { true } else { false } }
    }

    // MARK: - Running

    private func startBatch() {
        outcomes = []
        undoMap = [:]
        expectedTotal = 0
        freeSpaceAtStart = (try? VolumeStats.current())?.availableNow
    }

    private func pump() {
        guard !isRunning, !isPaused,
            let index = items.firstIndex(where: \.isWaiting)
        else { return }

        isRunning = true
        items[index].state = .running
        let work = items[index].work
        let id = items[index].id
        let executor = executor

        Task { [weak self] in
            // Detached so a five-minute lock wait happens anywhere but the main actor.
            let outcome = await Task.detached(priority: .utility) {
                switch work {
                case .rule(let finding): executor.perform(finding)
                case .sweep(let instruction): executor.perform(instruction)
                }
            }.value
            self?.complete(id, with: outcome)
        }
    }

    private func complete(_ id: Item.ID, with outcome: CleanupOutcome) {
        isRunning = false
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].state = .done(outcome.result)
        }
        if case .trashed(let moved) = outcome.result {
            undoMap.merge(moved) { current, _ in current }
        }
        outcomes.append(outcome)
        record(outcome)

        pump()
        finishIfDrained()
    }

    private func finishIfDrained() {
        guard !isBusy, !outcomes.isEmpty else { return }

        let after = (try? VolumeStats.current())?.availableNow
        var freed: Int64 = 0
        if let freeSpaceAtStart, let after { freed = max(0, after - freeSpaceAtStart) }

        let report = CleanupReport(
            outcomes: outcomes, measuredFreedBytes: freed, expectedBytes: expectedTotal,
            undoMap: undoMap, wasDryRun: false)

        log.info(
            "Kolejka pusta: do Kosza \(Format.bytes(report.trashedBytes)), "
                + "błędów \(report.failures.count), pominiętych \(report.refusals.count)")

        outcomes = []
        onDrained?(report)
    }

    // MARK: - Description

    private static func method(for work: Work) -> String {
        switch work {
        case .sweep(let instruction):
            return "do Kosza \(instruction.candidate.path)"
        case .rule(let finding):
            switch finding.rule.action.kind {
            case .command:
                let executable =
                    finding.rule.action.resolvedExecutable ?? "(nie znaleziono programu)"
                return ([executable] + (finding.rule.action.args ?? [])).joined(separator: " ")
            case .removeDirectory:
                return "do Kosza: \(finding.paths.joined(separator: ", "))"
            case .removeContents:
                return "do Kosza zawartość: \(finding.paths.joined(separator: ", "))"
            case .reportOnly:
                return "tylko informacyjna"
            }
        }
    }

    private func record(_ outcome: CleanupOutcome) {
        switch outcome.result {
        case .trashed(let moved):
            log.info(
                "  ✓ \(outcome.ruleTitle): do Kosza "
                    + Format.count(moved.count, "pozycja", "pozycje", "pozycji")
                    + " (\(Format.bytes(outcome.expectedBytes)))")
        case .commandSucceeded(let output):
            let tail = output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(200)
            log.info(
                "  ✓ \(outcome.ruleTitle): polecenie zakończone"
                    + (tail.isEmpty ? "" : " — \(tail)")
            )
        case .refused(let reason):
            log.warning("  ⤫ \(outcome.ruleTitle): pominięto — \(reason)")
        case .failed(let reason):
            log.error("  ✗ \(outcome.ruleTitle): \(reason)")
        case .wouldHaveActed(let description):
            log.info("  · \(outcome.ruleTitle): próba na sucho — \(description)")
        }
    }
}
