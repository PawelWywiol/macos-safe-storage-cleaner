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
            /// Parked by the user. Skipped until they put it back.
            case held
            case running
            /// Stop requested; the tool is still unwinding.
            case stopping
            case done(CleanupOutcome.Result)
        }

        public let id = UUID()
        public let title: String
        /// How the work will be carried out, in one line — the command or the path.
        public let method: String
        public let expectedBytes: Int64
        /// Skips the Trash. Chosen for one run at a time and never stored anywhere.
        public let permanent: Bool
        public fileprivate(set) var state: State = .waiting

        let work: Work

        public var isWaiting: Bool { state == .waiting }
        /// Still has work left to do, whether or not it is allowed to run right now.
        public var isPending: Bool { state == .waiting || state == .held }
        public var isActive: Bool { state == .running || state == .stopping }
        public var isFinished: Bool { if case .done = state { true } else { false } }
    }

    public private(set) var items: [Item] = []
    /// Set by the user, for the whole queue. Individual items can also be parked on their own.
    public private(set) var isPaused = false
    public private(set) var isRunning = false

    /// Called once the queue empties, with everything that happened since it last stood idle.
    public var onDrained: ((CleanupReport) -> Void)?

    private let executor: CleanupExecutor
    private let permanentExecutor: CleanupExecutor
    private let log: ActivityLog
    private var outcomes: [CleanupOutcome] = []
    private var undoMap: [String: String] = [:]
    private var expectedTotal: Int64 = 0
    private var freeSpaceAtStart: Int64?

    /// What to do with the running item once it actually stops. Only one item ever runs, so one
    /// slot is enough.
    private enum StopIntent { case hold, remove }
    private var stopIntent: StopIntent?
    private var runningJob: Task<CleanupOutcome, Never>?

    /// Two executors rather than a flag, so nothing can flip a Trash run into a deleting one
    /// half way through: the object that deletes is a different object, built once.
    public init(executor: CleanupExecutor, permanentExecutor: CleanupExecutor, log: ActivityLog) {
        self.executor = executor
        self.permanentExecutor = permanentExecutor
        self.log = log
    }

    public var waitingCount: Int { items.filter(\.isWaiting).count }
    public var heldCount: Int { items.filter { $0.state == .held }.count }
    /// Everything that has not finished: waiting, parked, or in flight.
    public var pendingCount: Int { items.filter { $0.isPending || $0.isActive }.count }
    public var isBusy: Bool { pendingCount > 0 }
    public var remainingBytes: Int64 {
        items.filter { $0.isPending || $0.isActive }.reduce(0) { $0 + $1.expectedBytes }
    }

    // MARK: - Queueing

    public func enqueue(_ work: [Work], label: String, permanently: Bool = false) {
        guard !work.isEmpty else { return }

        beginIfIdle()
        for unit in work {
            items.append(
                Item(
                    title: unit.title, method: Self.method(for: unit, permanent: permanently),
                    expectedBytes: unit.expectedBytes, permanent: permanently, work: unit))
        }
        expectedTotal += work.reduce(0) { $0 + $1.expectedBytes }

        log.info(
            "Kolejka — \(label): dodano "
                + Format.count(work.count, "pozycję", "pozycje", "pozycji")
                + (permanently ? " — USUWANIE TRWAŁE, z pominięciem Kosza" : ""))
        for unit in work {
            log.info("  → \(unit.title): \(Self.method(for: unit, permanent: permanently))")
        }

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

    // MARK: - Single items

    /// Parks one item. A waiting item simply stops being eligible; a running one is asked to
    /// stop and comes back parked, so the user can start it again from the top.
    public func hold(_ id: Item.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        switch items[index].state {
        case .waiting:
            items[index].state = .held
            log.info("Wstrzymano w kolejce: \(items[index].title)")
        case .running:
            items[index].state = .stopping
            stopIntent = .hold
            runningJob?.cancel()
            log.warning("Zatrzymywanie: \(items[index].title)")
        case .held, .stopping, .done:
            return
        }
    }

    /// Puts a parked or finished item back in line. A finished one runs again from the start —
    /// everything already gone is simply not there any more, which the executor treats as
    /// nothing to do rather than an error.
    public func requeue(_ id: Item.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }),
            !items[index].isActive, items[index].state != .waiting
        else { return }

        let wasFinished = items[index].isFinished
        beginIfIdle()
        items[index].state = .waiting
        if wasFinished { expectedTotal += items[index].expectedBytes }
        log.info("Ponownie w kolejce: \(items[index].title)")
        pump()
    }

    /// Drops one item whatever it is doing. A running one is stopped first and leaves the list
    /// when it has actually let go.
    public func remove(_ id: Item.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }

        if items[index].isActive {
            items[index].state = .stopping
            stopIntent = .remove
            runningJob?.cancel()
            log.warning("Zatrzymywanie i usuwanie z kolejki: \(items[index].title)")
            return
        }

        let removed = items.remove(at: index)
        if !removed.isFinished { expectedTotal -= removed.expectedBytes }
        log.info("Usunięto z kolejki: \(removed.title)")
        finishIfDrained()
    }

    public func canMove(_ id: Item.ID, up: Bool) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].isPending
        else { return false }
        return neighbour(of: index, step: up ? -1 : 1) != nil
    }

    public func move(_ id: Item.ID, up: Bool) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].isPending,
            let target = neighbour(of: index, step: up ? -1 : 1)
        else { return }
        items.swapAt(index, target)
    }

    /// The nearest item in that direction that is also waiting its turn. Skipping over finished
    /// and running rows keeps the order the user sets meaningful — those cannot be overtaken.
    private func neighbour(of index: Int, step: Int) -> Int? {
        var candidate = index + step
        while items.indices.contains(candidate) {
            if items[candidate].isPending { return candidate }
            candidate += step
        }
        return nil
    }

    public func removeAllWaiting() {
        let dropped = items.filter(\.isPending)
        guard !dropped.isEmpty else { return }
        items.removeAll(where: \.isPending)
        expectedTotal -= dropped.reduce(0) { $0 + $1.expectedBytes }
        log.info(
            "Wyczyszczono kolejkę: "
                + Format.count(dropped.count, "pozycja", "pozycje", "pozycji"))
        finishIfDrained()
    }

    /// Clears finished rows so the tab shows what is left to do, not a history — that is what
    /// the log is for.
    public func clearFinished() {
        items.removeAll(where: \.isFinished)
    }

    // MARK: - Running

    private func beginIfIdle() {
        guard !isBusy else { return }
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
        let executor = items[index].permanent ? permanentExecutor : executor

        // Detached so a five-minute lock wait happens anywhere but the main actor, and held onto
        // so the user can cancel it: a detached task does not inherit anyone else's cancellation.
        let job = Task.detached(priority: .utility) {
            switch work {
            case .rule(let finding): executor.perform(finding)
            case .sweep(let instruction): executor.perform(instruction)
            }
        }
        runningJob = job

        Task { [weak self] in
            let outcome = await job.value
            self?.complete(id, with: outcome)
        }
    }

    private func complete(_ id: Item.ID, with outcome: CleanupOutcome) {
        isRunning = false
        runningJob = nil
        let intent = stopIntent
        stopIntent = nil

        if case .trashed(let moved) = outcome.result {
            undoMap.merge(moved) { current, _ in current }
        }
        outcomes.append(outcome)
        record(outcome)

        if let index = items.firstIndex(where: { $0.id == id }) {
            switch intent {
            case .remove:
                expectedTotal -= items[index].expectedBytes
                items.remove(at: index)
            case .hold:
                items[index].state = .held
            case nil:
                items[index].state = .done(outcome.result)
            }
        }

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
                + "usunięto trwale \(Format.bytes(report.deletedBytes)), "
                + "błędów \(report.failures.count), pominiętych \(report.refusals.count)")

        outcomes = []
        onDrained?(report)
    }

    // MARK: - Description

    private static func method(for work: Work, permanent: Bool) -> String {
        let verb = permanent ? "usuń trwale" : "do Kosza"
        switch work {
        case .sweep(let instruction):
            return "\(verb) \(instruction.candidate.path)"
        case .rule(let finding):
            switch finding.rule.action.kind {
            case .command:
                let executable =
                    finding.rule.action.resolvedExecutable ?? "(nie znaleziono programu)"
                return ([executable] + (finding.rule.action.args ?? [])).joined(separator: " ")
            case .removeDirectory:
                return "\(verb): \(finding.paths.joined(separator: ", "))"
            case .removeContents:
                return "\(verb) zawartość: \(finding.paths.joined(separator: ", "))"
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
        case .deleted(let items):
            log.warning(
                "  ✓ \(outcome.ruleTitle): usunięto trwale "
                    + Format.count(items.count, "pozycja", "pozycje", "pozycji")
                    + " (\(Format.bytes(outcome.expectedBytes))) — bez możliwości cofnięcia")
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
