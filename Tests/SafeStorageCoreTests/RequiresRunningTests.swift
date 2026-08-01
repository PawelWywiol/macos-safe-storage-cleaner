import Foundation
import Testing

@testable import SafeStorageCore

/// A rule that delegates to a daemon is only useful while the daemon is up. Before this existed,
/// `docker system prune` offered gigabytes with Docker Desktop closed and then failed with a
/// socket error the user could not act on.
@Suite("requiresRunning")
struct RequiresRunningTests {

    private let docker = ProcessMatcher(
        kind: .bundleIdentifier, value: "com.docker.docker", displayName: "Docker Desktop")

    private struct FakeInspector: ProcessInspector {
        let snapshotValue: ProcessSnapshot
        func snapshot() -> ProcessSnapshot { snapshotValue }
    }

    private func guardWith(running: Set<String>) -> ProcessGuard {
        ProcessGuard(inspector: FakeInspector(snapshotValue: .init(bundleIdentifiers: running)))
    }

    private func rule(requiring matcher: ProcessMatcher) -> Rule {
        Rule(
            id: "docker.builder-prune", app: "Docker", title: "Cache budowania obrazów",
            tier: .safe, detect: "/Applications/Docker.app",
            action: RuleAction(kind: .command, bins: ["/bin/echo"], args: ["x"]),
            requiresRunning: [matcher],
            reclaims: "cache", source: "https://docs.docker.com")
    }

    private func finding(missing: [ProcessMatcher]) -> Finding {
        var measurement = DirectoryMeasurer.Measurement()
        measurement.allocatedSize = 3_500_000_000
        return Finding(
            rule: rule(requiring: docker), paths: ["/Applications/Docker.app"],
            measurement: measurement, missing: missing, passesAgeGate: true)
    }

    @Test("A stopped daemon is reported as missing, a running one is not")
    func detection() {
        #expect(guardWith(running: []).missing(among: [docker]) == [docker])
        #expect(guardWith(running: ["com.docker.docker"]).missing(among: [docker]).isEmpty)
    }

    @Test("No requirement means nothing is missing, and no process table is read")
    func emptyRequirement() {
        #expect(guardWith(running: []).missing(among: []).isEmpty)
    }

    @Test("The row is disabled and says what to start")
    func blocksTheRow() {
        let blocked = finding(missing: [docker])
        #expect(!blocked.isActionable)
        #expect(blocked.blockedReason == "Uruchom Docker Desktop")

        let ready = finding(missing: [])
        #expect(ready.isActionable)
        #expect(ready.blockedReason == nil)
    }

    /// The scan may be minutes old; quitting Docker in between must not produce a socket error.
    @Test("Execution refuses rather than running a command that cannot work")
    func refusesAtExecutionTime() throws {
        let executor = CleanupExecutor(
            denylist: Denylist(entries: []),
            processGuard: guardWith(running: []),
            commandRunner: FailingRunner())

        let report = executor.execute([finding(missing: [docker])])
        let outcome = try #require(report.outcomes.first)

        #expect(outcome.result == .refused(reason: "Nie działa: Docker Desktop"))
        #expect(report.failures.isEmpty)
        #expect(report.trashedBytes == 0)
    }

    @Test("With the daemon up the rule runs normally")
    func runsWhenPresent() throws {
        let executor = CleanupExecutor(
            denylist: Denylist(entries: []),
            processGuard: guardWith(running: ["com.docker.docker"]),
            commandRunner: SucceedingRunner())

        let outcome = try #require(executor.execute([finding(missing: [])]).outcomes.first)
        #expect(outcome.succeeded)
    }

    @Test("The shipped Docker rules declare the requirement")
    func catalogDeclaresIt() throws {
        let catalog = try RuleCatalog.bundled()
        for id in ["docker.system-prune", "docker.builder-prune"] {
            let rule = try #require(catalog.rules.first { $0.id == id })
            #expect(rule.requiresRunning.map(\.value) == ["com.docker.docker"])
        }
    }

    @Test("Rules that omit the fields keep working")
    func fieldIsOptional() throws {
        let json = """
            {"id":"x","app":"a","title":"t","tier":"safe","detect":"/tmp",
             "action":{"kind":"removeDirectory","path":"/tmp/x"},
             "reclaims":"r","source":"https://example.com"}
            """
        let decoded = try JSONDecoder().decode(Rule.self, from: Data(json.utf8))
        #expect(decoded.requiresRunning.isEmpty)
        #expect(decoded.requiresReady == nil)
        #expect(decoded.resolvedProbe == nil)
    }

    // MARK: - Readiness probe

    /// The case that proved the process check insufficient: Docker Desktop open,
    /// `com.docker.backend` alive, socket accepting connections — and every API route answering
    /// 500 because the engine in the VM had not come up. Only the tool's own answer catches it.
    private func probingRule() -> Rule {
        Rule(
            id: "docker.builder-prune", app: "Docker", title: "Cache budowania obrazów",
            tier: .safe, detect: "/Applications/Docker.app",
            action: RuleAction(kind: .command, bins: ["/bin/echo"], args: ["builder", "prune"]),
            requiresReady: ReadinessProbe(
                args: ["version"], unavailable: "Silnik Dockera nie odpowiada"),
            reclaims: "cache", source: "https://docs.docker.com")
    }

    private func probedFinding(unavailable: String?) -> Finding {
        var measurement = DirectoryMeasurer.Measurement()
        measurement.allocatedSize = 1_750_000_000
        return Finding(
            rule: probingRule(), paths: ["/Applications/Docker.app"], measurement: measurement,
            unavailable: unavailable, passesAgeGate: true)
    }

    @Test("The probe defaults to the action's own executable")
    func probeReusesActionBins() throws {
        let probe = try #require(probingRule().resolvedProbe)
        #expect(probe.executable == "/bin/echo")
        #expect(probe.args == ["version"])
        #expect(probe.unavailable == "Silnik Dockera nie odpowiada")
    }

    @Test("A failed probe disables the row and says so in the rule's own words")
    func probeBlocksTheRow() {
        let blocked = probedFinding(unavailable: "Silnik Dockera nie odpowiada")
        #expect(!blocked.isActionable)
        #expect(blocked.blockedReason == "Silnik Dockera nie odpowiada")
        #expect(probedFinding(unavailable: nil).isActionable)
    }

    @Test("Execution probes first and refuses without running the cleanup")
    func probeRefusesAtExecutionTime() throws {
        let runner = ScriptedRunner(probeExitCode: 1)
        let executor = CleanupExecutor(
            denylist: Denylist(entries: []),
            processGuard: guardWith(running: []),
            commandRunner: runner)

        let outcome = try #require(
            executor.execute([probedFinding(unavailable: nil)]).outcomes.first)

        #expect(outcome.result == .refused(reason: "Silnik Dockera nie odpowiada"))
        #expect(runner.invocations.value == [["version"]])
    }

    @Test("A passing probe lets the cleanup run")
    func probePassesThrough() throws {
        let runner = ScriptedRunner(probeExitCode: 0)
        let executor = CleanupExecutor(
            denylist: Denylist(entries: []),
            processGuard: guardWith(running: []),
            commandRunner: runner)

        let outcome = try #require(
            executor.execute([probedFinding(unavailable: nil)]).outcomes.first)

        #expect(outcome.succeeded)
        #expect(runner.invocations.value == [["version"], ["builder", "prune"]])
    }

    @Test("The shipped Docker rules probe the engine, not just the app")
    func catalogDeclaresTheProbe() throws {
        let catalog = try RuleCatalog.bundled()
        for id in ["docker.system-prune", "docker.builder-prune"] {
            let rule = try #require(catalog.rules.first { $0.id == id })
            let probe = try #require(rule.requiresReady)
            #expect(probe.args.first == "version")
            #expect(!probe.unavailable.isEmpty)
        }
    }

    /// Records what was run and fails the probe or not, so a test can assert that the cleanup
    /// command never ran.
    private final class ScriptedRunner: CommandExecuting, @unchecked Sendable {
        let invocations = Locked<[[String]]>([])
        private let probeExitCode: Int32

        init(probeExitCode: Int32) { self.probeExitCode = probeExitCode }

        func run(
            executable: String, arguments: [String], timeout: TimeInterval
        ) throws
            -> CommandResult
        {
            invocations.mutate { $0.append(arguments) }
            let isProbe = arguments == ["version"]
            return CommandResult(exitCode: isProbe ? probeExitCode : 0)
        }
    }

    private final class Locked<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: Value

        init(_ value: Value) { storage = value }

        var value: Value { lock.withLock { storage } }
        func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&storage) } }
    }

    private struct FailingRunner: CommandExecuting {
        func run(
            executable: String, arguments: [String], timeout: TimeInterval
        ) throws
            -> CommandResult
        {
            Issue.record("The command must not run when the daemon is down")
            return CommandResult(exitCode: 1, standardOutput: "", standardError: "")
        }
    }

    private struct SucceedingRunner: CommandExecuting {
        func run(
            executable: String, arguments: [String], timeout: TimeInterval
        ) throws
            -> CommandResult
        {
            CommandResult(exitCode: 0, standardOutput: "ok", standardError: "")
        }
    }
}
