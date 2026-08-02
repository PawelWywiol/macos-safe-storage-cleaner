import Foundation
import Testing

@testable import SafeStorageCore

/// The bug behind this queue: a measured run took 5 minutes 4 seconds with the whole app frozen,
/// most of it one `uv cache prune` waiting on a lock. Cleanup work cannot share a thread with the
/// window reporting it.
@MainActor
@Suite("CleanupQueue")
struct CleanupQueueTests {

    private func makeQueue(runner: CommandExecuting) -> (CleanupQueue, ActivityLog) {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("queue-log-\(UUID().uuidString).log")
        let log = ActivityLog(url: url)
        let executor = CleanupExecutor(
            denylist: Denylist(entries: []), commandRunner: runner)
        return (CleanupQueue(executor: executor, log: log), log)
    }

    private func work(_ name: String, bytes: Int64 = 1_000_000) -> CleanupQueue.Work {
        let rule = Rule(
            id: name, app: "test", title: name, tier: .safe, detect: "/bin/echo",
            action: RuleAction(kind: .command, bins: ["/bin/echo"], args: [name]),
            reclaims: "r", source: "https://example.com")
        var measurement = DirectoryMeasurer.Measurement()
        measurement.allocatedSize = bytes
        return .rule(
            Finding(
                rule: rule, paths: ["/bin/echo"], measurement: measurement, passesAgeGate: true))
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool, _ comment: Comment,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        for _ in 0..<400 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record(comment, sourceLocation: sourceLocation)
    }

    @Test("Enqueueing returns immediately instead of waiting for the work")
    func doesNotBlock() async {
        let runner = SlowRunner(delay: .milliseconds(150))
        let (queue, _) = makeQueue(runner: runner)

        queue.enqueue([work("a")], label: "test")

        // The whole point: control is back here while the item is still in flight.
        #expect(queue.items.first?.state != .done(.commandSucceeded(output: "")))
        #expect(queue.isBusy)

        await waitUntil({ !queue.isBusy }, "the queue never drained")
        #expect(queue.items.first?.state == .done(.commandSucceeded(output: "a\n")))
    }

    /// Two package managers pruning shared caches at once is how a cleaner corrupts one.
    @Test("Items run strictly one at a time")
    func runsSerially() async {
        let runner = SlowRunner(delay: .milliseconds(30))
        let (queue, _) = makeQueue(runner: runner)

        queue.enqueue([work("a"), work("b"), work("c")], label: "test")
        await waitUntil({ !queue.isBusy }, "the queue never drained")

        #expect(runner.peakConcurrency.value == 1)
        #expect(runner.order.value == [["a"], ["b"], ["c"]])
    }

    @Test("Pausing leaves the running item alone and holds the rest")
    func pauseStopsAfterCurrent() async {
        let runner = SlowRunner(delay: .milliseconds(80))
        let (queue, _) = makeQueue(runner: runner)

        queue.enqueue([work("a"), work("b"), work("c")], label: "test")
        queue.pause()

        await waitUntil({ !queue.isRunning }, "the running item never finished")

        #expect(queue.isPaused)
        #expect(queue.waitingCount == 2)
        // The one already in flight was allowed to finish rather than killed.
        #expect(runner.order.value == [["a"]])

        queue.resume()
        await waitUntil({ !queue.isBusy }, "the queue never resumed")
        #expect(runner.order.value == [["a"], ["b"], ["c"]])
    }

    @Test("A removed item never runs")
    func removeWaiting() async {
        let runner = SlowRunner(delay: .milliseconds(60))
        let (queue, _) = makeQueue(runner: runner)

        queue.enqueue([work("a"), work("b"), work("c")], label: "test")
        let doomed = queue.items[1].id
        queue.remove(doomed)

        #expect(queue.items.count == 2)
        await waitUntil({ !queue.isBusy }, "the queue never drained")
        #expect(runner.order.value == [["a"], ["c"]])
    }

    @Test("The running item cannot be removed")
    func cannotRemoveRunning() async {
        let runner = SlowRunner(delay: .milliseconds(120))
        let (queue, _) = makeQueue(runner: runner)

        queue.enqueue([work("a")], label: "test")
        await waitUntil({ queue.isRunning }, "nothing started running")

        queue.remove(queue.items[0].id)
        #expect(queue.items.count == 1)

        await waitUntil({ !queue.isBusy }, "the queue never drained")
    }

    @Test("Dropping every waiting item drains the queue and still reports")
    func removeAllWaiting() async {
        let runner = SlowRunner(delay: .milliseconds(40))
        let (queue, _) = makeQueue(runner: runner)

        var reports: [CleanupReport] = []
        queue.onDrained = { reports.append($0) }

        queue.enqueue([work("a"), work("b"), work("c")], label: "test")
        queue.removeAllWaiting()
        await waitUntil({ !queue.isBusy }, "the queue never drained")

        #expect(runner.order.value == [["a"]])
        #expect(reports.count == 1)
        #expect(reports.first?.outcomes.count == 1)
    }

    @Test("One report per batch, covering everything that ran")
    func reportsOnceWhenDrained() async {
        let runner = SlowRunner(delay: .milliseconds(10))
        let (queue, _) = makeQueue(runner: runner)

        var reports: [CleanupReport] = []
        queue.onDrained = { reports.append($0) }

        queue.enqueue([work("a", bytes: 10), work("b", bytes: 20)], label: "test")
        await waitUntil({ !queue.isBusy }, "the queue never drained")

        #expect(reports.count == 1)
        #expect(reports.first?.outcomes.count == 2)
        #expect(reports.first?.expectedBytes == 30)
    }

    @Test("Everything that happened is written to the log")
    func logsWhatHappened() async {
        let runner = SlowRunner(delay: .milliseconds(10))
        let (queue, log) = makeQueue(runner: runner)

        queue.enqueue([work("a")], label: "profil „x”")
        await waitUntil({ !queue.isBusy }, "the queue never drained")

        let text = log.plainText
        #expect(text.contains("Kolejka — profil „x”: dodano 1 pozycję"))
        #expect(text.contains("/bin/echo a"))
        #expect(text.contains("Kolejka pusta"))
    }

    /// Sleeps, records the order it was called in, and tracks how many calls overlapped.
    private final class SlowRunner: CommandExecuting, @unchecked Sendable {
        let order = Locked<[[String]]>([])
        let peakConcurrency = Locked<Int>(0)
        private let active = Locked<Int>(0)
        private let delay: Duration

        init(delay: Duration) { self.delay = delay }

        func run(
            executable: String, arguments: [String], timeout: TimeInterval
        ) throws
            -> CommandResult
        {
            active.mutate { $0 += 1 }
            peakConcurrency.mutate { $0 = max($0, active.value) }
            order.mutate { $0.append(arguments) }
            Thread.sleep(forTimeInterval: Double(delay.components.attoseconds) / 1e18)
            active.mutate { $0 -= 1 }
            return CommandResult(exitCode: 0, standardOutput: arguments.joined() + "\n")
        }
    }

    private final class Locked<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: Value

        init(_ value: Value) { storage = value }

        var value: Value { lock.withLock { storage } }
        func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&storage) } }
    }
}
