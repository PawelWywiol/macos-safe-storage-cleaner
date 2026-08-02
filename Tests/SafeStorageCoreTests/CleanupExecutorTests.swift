import Foundation
import Testing

@testable import SafeStorageCore

/// Records what would have been removed instead of touching the real Trash.
private final class RecordingRemover: ItemRemover, @unchecked Sendable {
    private let lock = NSLock()
    private var _removed: [String] = []
    var failOn: Set<String> = []

    var removed: [String] {
        lock.lock()
        defer { lock.unlock() }
        return _removed
    }

    func trash(_ url: URL) throws -> URL {
        if failOn.contains(url.lastPathComponent) {
            throw TrashRemover.Failure.underlying(url.path)
        }
        lock.lock()
        _removed.append(url.path)
        lock.unlock()
        // Actually move it so subsequent measurements reflect reality.
        let destination = URL(fileURLWithPath: url.path + ".trashed")
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
}

private struct RecordingCommandRunner: CommandExecuting {
    let result: CommandResult
    let recorder: Recorder

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var invocations: [(String, [String])] = []
        func record(_ executable: String, _ arguments: [String]) {
            lock.lock()
            invocations.append((executable, arguments))
            lock.unlock()
        }
    }

    func run(
        executable: String, arguments: [String], timeout: TimeInterval
    ) throws
        -> CommandResult
    {
        recorder.record(executable, arguments)
        return result
    }
}

private struct StubInspector: ProcessInspector {
    var bundles: Set<String> = []
    func snapshot() -> ProcessSnapshot { ProcessSnapshot(bundleIdentifiers: bundles) }
}

@Suite("CleanupExecutor")
struct CleanupExecutorTests {

    private func finding(
        _ rule: Rule, paths: [String], blockers: [ProcessMatcher] = [], bytes: Int64 = 1000
    ) -> Finding {
        var measurement = DirectoryMeasurer.Measurement()
        measurement.allocatedSize = bytes
        return Finding(
            rule: rule, paths: paths, measurement: measurement, blockers: blockers,
            passesAgeGate: true)
    }

    private func rule(
        id: String = "test.rule", tier: Tier = .safe, action: RuleAction,
        requiresQuit: [ProcessMatcher] = []
    ) -> Rule {
        Rule(
            id: id, app: "Test", title: "Cache testowy", tier: tier, detect: "/tmp",
            action: action, requiresQuit: requiresQuit, reclaims: "nic",
            source: "https://example.com")
    }

    private func executor(
        remover: ItemRemover,
        denying: [String] = [],
        running: Set<String> = [],
        commandRunner: CommandExecuting = RecordingCommandRunner(
            result: CommandResult(exitCode: 0), recorder: .init()),
        dryRun: Bool = false
    ) -> CleanupExecutor {
        CleanupExecutor(
            denylist: Denylist(entries: denying.map { .init(path: $0, reason: "chronione") }),
            firmlinks: FirmlinkBoundaries(paths: []),
            processGuard: ProcessGuard(inspector: StubInspector(bundles: running)),
            remover: remover,
            commandRunner: commandRunner,
            dryRun: dryRun
        )
    }

    // MARK: - Removal

    @Test("removeContents trashes the children and keeps the directory")
    func removeContentsKeepsDirectory() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let cache = try tree.directory("Cache")
        try tree.file("Cache/a.bin", bytes: 10)
        try tree.file("Cache/b.bin", bytes: 10)

        let remover = RecordingRemover()
        let report = executor(remover: remover).execute([
            finding(
                rule(action: .init(kind: .removeContents, path: cache.path)),
                paths: [cache.path])
        ])

        #expect(remover.removed.count == 2)
        #expect(FileManager.default.fileExists(atPath: cache.path), "the directory must survive")
        #expect(report.outcomes.allSatisfy { $0.succeeded })
        #expect(report.undoMap.count == 2)
    }

    @Test("removeDirectory trashes the directory itself")
    func removeDirectoryRemovesRoot() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let target = try tree.directory("GPUCache")
        try tree.file("GPUCache/a.bin", bytes: 10)

        let remover = RecordingRemover()
        _ = executor(remover: remover).execute([
            finding(
                rule(action: .init(kind: .removeDirectory, path: target.path)),
                paths: [target.path])
        ])

        #expect(remover.removed == [target.path])
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    /// The opt-in path. Runs against a temporary tree with the real `PermanentRemover`, because
    /// the thing worth proving is that the files are actually gone and that nothing offers an
    /// undo for them.
    @Test("Permanent deletion removes the files and offers no undo")
    func permanentDeletionLeavesNothingToRestore() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let target = try tree.directory("GPUCache")
        try tree.file("GPUCache/a.bin", bytes: 10)

        let report = executor(remover: PermanentRemover()).execute([
            finding(
                rule(action: .init(kind: .removeDirectory, path: target.path)),
                paths: [target.path])
        ])

        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(report.undoMap.isEmpty, "a deleted file must never look restorable")
        #expect(report.trashedBytes == 0)
        #expect(report.deletedBytes == 1000)
        #expect(report.outcomes.first?.result == .deleted(items: [target.path]))
    }

    @Test("The same rule without the opt-in goes to the Trash and stays undoable")
    func defaultRouteStaysReversible() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let target = try tree.directory("GPUCache")
        try tree.file("GPUCache/a.bin", bytes: 10)

        let report = executor(remover: RecordingRemover()).execute([
            finding(
                rule(action: .init(kind: .removeDirectory, path: target.path)),
                paths: [target.path])
        ])

        #expect(report.deletedBytes == 0)
        #expect(report.trashedBytes == 1000)
        #expect(report.undoMap.count == 1)
    }

    @Test("An already-empty directory is reported, not treated as a failure")
    func emptyDirectoryIsRefusedGracefully() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let cache = try tree.directory("Cache")

        let report = executor(remover: RecordingRemover()).execute([
            finding(
                rule(action: .init(kind: .removeContents, path: cache.path)),
                paths: [cache.path])
        ])

        #expect(report.refusals.count == 1)
        #expect(report.failures.isEmpty)
    }

    @Test("A path that vanished between scan and cleanup is skipped silently")
    func vanishedPathIsSkipped() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let ghost = tree.root.appendingPathComponent("Cache/gone.bin")

        let remover = RecordingRemover()
        let report = executor(remover: remover).execute([
            finding(
                rule(action: .init(kind: .removeDirectory, path: ghost.path)),
                paths: [ghost.path])
        ])

        #expect(remover.removed.isEmpty)
        #expect(report.failures.isEmpty)
    }

    // MARK: - Guards re-run at execution time

    @Test("A process that started after the scan blocks the cleanup")
    func processStartedAfterScanBlocks() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let cache = try tree.directory("Cache")
        try tree.file("Cache/a.bin", bytes: 10)

        let chrome = ProcessMatcher(
            kind: .bundleIdentifier, value: "com.google.Chrome", displayName: "Google Chrome")
        let remover = RecordingRemover()

        // The finding was produced when Chrome was not running.
        let stale = finding(
            rule(action: .init(kind: .removeContents, path: cache.path), requiresQuit: [chrome]),
            paths: [cache.path], blockers: [])

        let report = executor(remover: remover, running: ["com.google.Chrome"]).execute([stale])

        #expect(remover.removed.isEmpty, "a stale scan verdict must not be trusted")
        #expect(report.refusals.count == 1)
    }

    @Test("A denied path is refused even when a rule asks for it")
    func denylistIsEnforcedAtExecution() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let cache = try tree.directory("Cache")
        try tree.file("Cache/a.bin", bytes: 10)

        let remover = RecordingRemover()
        let report = executor(remover: remover, denying: [cache.path]).execute([
            finding(
                rule(action: .init(kind: .removeContents, path: cache.path)),
                paths: [cache.path])
        ])

        #expect(remover.removed.isEmpty)
        #expect(report.refusals.count == 1)
    }

    @Test("A symlink among the children is refused rather than followed")
    func symlinkChildRefused() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let cache = try tree.directory("Cache")
        let outside = try tree.file("Precious/data.bin", bytes: 100)
        try tree.symlink("Cache/link", to: outside)

        let remover = RecordingRemover()
        _ = executor(remover: remover).execute([
            finding(
                rule(action: .init(kind: .removeContents, path: cache.path)),
                paths: [cache.path])
        ])

        #expect(remover.removed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: outside.path), "the target must survive")
    }

    @Test("A report-only rule is never executed")
    func reportOnlyIsNeverExecuted() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let dir = try tree.directory("Protected")
        try tree.file("Protected/a.bin", bytes: 10)

        let remover = RecordingRemover()
        let report = executor(remover: remover).execute([
            finding(
                rule(id: "r", tier: .protected, action: .init(kind: .reportOnly, path: dir.path)),
                paths: [dir.path])
        ])

        #expect(remover.removed.isEmpty)
        #expect(report.refusals.count == 1)
    }

    // MARK: - Commands

    @Test("A command rule runs the tool's own cleanup command")
    func commandIsInvoked() throws {
        let recorder = RecordingCommandRunner.Recorder()
        let runner = RecordingCommandRunner(result: CommandResult(exitCode: 0), recorder: recorder)

        let report = executor(remover: RecordingRemover(), commandRunner: runner).execute([
            finding(
                rule(action: .init(kind: .command, bins: ["/bin/ls"], args: ["cache", "prune"])),
                paths: ["/tmp"])
        ])

        #expect(recorder.invocations.count == 1)
        #expect(recorder.invocations.first?.1 == ["cache", "prune"])
        #expect(report.outcomes.allSatisfy { $0.succeeded })
    }

    @Test("A non-zero exit code is reported as a failure, not silently ignored")
    func commandFailureIsReported() throws {
        let runner = RecordingCommandRunner(
            result: CommandResult(exitCode: 2, standardError: "boom"), recorder: .init())

        let report = executor(remover: RecordingRemover(), commandRunner: runner).execute([
            finding(
                rule(action: .init(kind: .command, bins: ["/bin/ls"], args: [])),
                paths: ["/tmp"])
        ])

        #expect(report.failures.count == 1)
    }

    @Test("A command whose executable is not installed is refused, not attempted")
    func missingExecutableRefused() throws {
        let recorder = RecordingCommandRunner.Recorder()
        let runner = RecordingCommandRunner(result: CommandResult(exitCode: 0), recorder: recorder)

        let report = executor(remover: RecordingRemover(), commandRunner: runner).execute([
            finding(
                rule(action: .init(kind: .command, bins: ["/nonexistent-9f3a/tool"], args: [])),
                paths: ["/tmp"])
        ])

        #expect(recorder.invocations.isEmpty)
        #expect(report.refusals.count == 1)
    }

    // MARK: - Dry run and undo

    @Test("A dry run touches nothing")
    func dryRunTouchesNothing() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let cache = try tree.directory("Cache")
        let file = try tree.file("Cache/a.bin", bytes: 10)

        let remover = RecordingRemover()
        let report = executor(remover: remover, dryRun: true).execute([
            finding(
                rule(action: .init(kind: .removeContents, path: cache.path)),
                paths: [cache.path])
        ])

        #expect(remover.removed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(report.wasDryRun)
        #expect(report.outcomes.allSatisfy { $0.succeeded })
    }

    @Test("Undo puts trashed items back where they were")
    func undoRestoresItems() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let cache = try tree.directory("Cache")
        let file = try tree.file("Cache/a.bin", bytes: 10)

        let sut = executor(remover: RecordingRemover())
        let report = sut.execute([
            finding(
                rule(action: .init(kind: .removeContents, path: cache.path)),
                paths: [cache.path])
        ])
        #expect(!FileManager.default.fileExists(atPath: file.path))

        let failures = sut.undo(report.undoMap)

        #expect(failures.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("The report keeps the expected figure alongside the measured one")
    func reportSeparatesExpectedFromMeasured() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let cache = try tree.directory("Cache")
        try tree.file("Cache/a.bin", bytes: 10)

        let report = executor(remover: RecordingRemover()).execute([
            finding(
                rule(action: .init(kind: .removeContents, path: cache.path)),
                paths: [cache.path], bytes: 4096)
        ])

        #expect(report.expectedBytes == 4096)
        #expect(report.measuredFreedBytes >= 0)
    }

    /// Trashing frees nothing — the Trash is on the same volume — so `measuredFreedBytes` is zero
    /// after a perfectly successful cleanup. Reporting only that number reads as "nothing
    /// happened", which is why the trashed total is carried separately.
    @Test("A successful trash reports its size even though nothing was freed yet")
    func trashedBytesSurviveAZeroMeasuredDelta() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let cache = try tree.directory("Cache")
        try tree.file("Cache/a.bin", bytes: 10)

        let report = executor(remover: RecordingRemover()).execute([
            finding(
                rule(action: .init(kind: .removeContents, path: cache.path)),
                paths: [cache.path], bytes: 4096)
        ])

        #expect(report.trashedBytes == 4096)
    }

    @Test("A refused rule contributes nothing to the trashed total")
    func refusedRuleIsNotCountedAsTrashed() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let cache = try tree.directory("Cache")

        let report = executor(remover: RecordingRemover()).execute([
            finding(
                rule(action: .init(kind: .reportOnly, path: cache.path)),
                paths: [cache.path], bytes: 4096)
        ])

        #expect(report.trashedBytes == 0)
    }

    // MARK: - Project sweeps

    private func sweepTarget(
        id: String = "node", relativePath: String = "node_modules",
        markers: [String] = ["package.json"]
    ) -> SweepTarget {
        SweepTarget(
            id: id, label: relativePath, ecosystem: "Node", relativePath: relativePath,
            markers: markers, tier: .caveat, reclaims: "deps", source: "https://example.com")
    }

    private func sweepExecutor(remover: ItemRemover, home: String) -> CleanupExecutor {
        CleanupExecutor(
            denylist: Denylist(entries: []),
            firmlinks: FirmlinkBoundaries(paths: []),
            processGuard: ProcessGuard(inspector: StubInspector(bundles: [])),
            remover: remover,
            dryRun: false,
            home: home
        )
    }

    @Test("A swept artifact goes to the Trash and can be undone")
    func sweepTrashesTheArtifact() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        try tree.file("code/app/package.json", bytes: 10)
        let modules = try tree.directory("code/app/node_modules")
        try tree.file("code/app/node_modules/dep.js", bytes: 4096)

        let remover = RecordingRemover()
        let report = sweepExecutor(remover: remover, home: tree.root.path).execute(
            [],
            sweeps: [
                SweepInstruction(
                    target: sweepTarget(),
                    candidate: SweepCandidate(
                        targetID: "node",
                        projectPath: tree.root.appendingPathComponent("code/app").path,
                        path: modules.path, measurement: .init()))
            ])

        #expect(remover.removed == [modules.path])
        #expect(report.undoMap.count == 1)
    }

    /// The scan's verdict is a snapshot. If the marker file is gone by the time the user
    /// presses the button, the directory is no longer demonstrably a dependency tree — and a
    /// cleaner that acts on a stale verdict is exactly how a cleaner deletes the wrong thing.
    @Test("A project that lost its marker file is refused at execution time")
    func vanishedMarkerRefusesTheSweep() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let modules = try tree.directory("code/app/node_modules")
        try tree.file("code/app/node_modules/dep.js", bytes: 4096)

        let remover = RecordingRemover()
        let report = sweepExecutor(remover: remover, home: tree.root.path).execute(
            [],
            sweeps: [
                SweepInstruction(
                    target: sweepTarget(),
                    candidate: SweepCandidate(
                        targetID: "node",
                        projectPath: tree.root.appendingPathComponent("code/app").path,
                        path: modules.path, measurement: .init()))
            ])

        #expect(remover.removed.isEmpty)
        #expect(report.refusals.count == 1)
    }

    /// A candidate is only ever allowed to name `<project>/<relative path>`. Without this the
    /// path in the candidate would be trusted, and a candidate is the one piece of state that
    /// travels from a scan minutes ago into a live deletion.
    @Test("A candidate whose path does not match its target is refused")
    func mismatchedPathRefusesTheSweep() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        try tree.file("code/app/package.json", bytes: 10)
        let source = try tree.directory("code/app/src")
        try tree.file("code/app/src/main.ts", bytes: 4096)

        let remover = RecordingRemover()
        let report = sweepExecutor(remover: remover, home: tree.root.path).execute(
            [],
            sweeps: [
                SweepInstruction(
                    target: sweepTarget(),
                    candidate: SweepCandidate(
                        targetID: "node",
                        projectPath: tree.root.appendingPathComponent("code/app").path,
                        path: source.path, measurement: .init()))
            ])

        #expect(remover.removed.isEmpty)
        #expect(report.refusals.count == 1)
    }

    @Test("A sweep pointed outside the home directory is refused")
    func sweepOutsideHomeIsRefused() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        try tree.file("code/app/package.json", bytes: 10)
        let modules = try tree.directory("code/app/node_modules")

        let remover = RecordingRemover()
        // A home directory the fixture does not live under: the same instruction that works
        // above must now be refused purely because of where it points.
        let report = sweepExecutor(remover: remover, home: "/nowhere").execute(
            [],
            sweeps: [
                SweepInstruction(
                    target: sweepTarget(),
                    candidate: SweepCandidate(
                        targetID: "node",
                        projectPath: tree.root.appendingPathComponent("code/app").path,
                        path: modules.path, measurement: .init()))
            ])

        #expect(remover.removed.isEmpty)
        #expect(report.refusals.count == 1)
    }
}

@Suite("SystemCommandRunner")
struct SystemCommandRunnerTests {

    @Test("Refuses a relative executable path")
    func refusesRelativePath() {
        #expect(throws: SystemCommandRunner.Failure.notAbsolutePath("ls")) {
            try SystemCommandRunner().run(executable: "ls", arguments: [], timeout: 5)
        }
    }

    @Test("Refuses an executable that does not exist")
    func refusesMissingExecutable() {
        #expect(throws: SystemCommandRunner.Failure.self) {
            try SystemCommandRunner().run(
                executable: "/nonexistent-9f3a/tool", arguments: [], timeout: 5)
        }
    }

    @Test("Captures output and exit code of a real command")
    func capturesOutput() throws {
        let result = try SystemCommandRunner().run(
            executable: "/bin/echo", arguments: ["hello"], timeout: 10)
        #expect(result.succeeded)
        #expect(result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) == "hello")
    }

    @Test("Reports a non-zero exit code rather than throwing")
    func reportsNonZeroExit() throws {
        let result = try SystemCommandRunner().run(
            executable: "/usr/bin/false", arguments: [], timeout: 10)
        #expect(!result.succeeded)
    }

    @Test("Runs with a minimal environment rather than inheriting the user's shell")
    func minimalEnvironment() throws {
        let result = try SystemCommandRunner().run(
            executable: "/usr/bin/printenv", arguments: ["PATH"], timeout: 10)
        #expect(
            result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                == "/usr/bin:/bin:/usr/sbin:/sbin")
    }
}
