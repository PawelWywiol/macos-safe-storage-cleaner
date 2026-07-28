import Foundation
import Testing

@testable import SafeStorageCore

@Suite("AgeGate")
struct AgeGateTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("An item older than the threshold is permitted")
    func oldEnough() {
        let gate = AgeGate(minimumAgeInDays: 7)
        #expect(gate.permits(modifiedAt: now.addingTimeInterval(-8 * 86_400), now: now))
    }

    @Test("An item younger than the threshold is refused")
    func tooRecent() {
        let gate = AgeGate(minimumAgeInDays: 7)
        #expect(!gate.permits(modifiedAt: now.addingTimeInterval(-30), now: now))
    }

    @Test("An unknown modification date is refused")
    func unknownDateRefused() {
        #expect(!AgeGate(minimumAgeInDays: 7).permits(modifiedAt: nil, now: now))
    }

    @Test("A zero-day gate permits everything, including unknown dates")
    func disabledGate() {
        let gate = AgeGate(minimumAgeInDays: 0)
        #expect(gate.permits(modifiedAt: nil, now: now))
        #expect(gate.permits(modifiedAt: now, now: now))
    }

    @Test("A negative threshold is clamped rather than inverting the check")
    func negativeClamped() {
        #expect(AgeGate(minimumAgeInDays: -5).minimumAge == 0)
    }

    @Test("A future modification date is refused")
    func futureDateRefused() {
        let gate = AgeGate(minimumAgeInDays: 7)
        #expect(!gate.permits(modifiedAt: now.addingTimeInterval(86_400), now: now))
    }
}

@Suite("Finding.blockedReason")
struct BlockedReasonTests {

    private func finding(minimumAgeInDays: Int?) -> Finding {
        let rule = Rule(
            id: "r", app: "A", title: "Cache", tier: .safe, detect: "/tmp",
            action: .init(kind: .removeContents, path: "/tmp/x"),
            minimumAgeInDays: minimumAgeInDays,
            reclaims: "n/a", source: "https://example.com")
        var measurement = DirectoryMeasurer.Measurement()
        measurement.allocatedSize = 1024
        measurement.fileCount = 1
        return Finding(
            rule: rule, paths: ["/tmp/x"], measurement: measurement, blockers: [],
            passesAgeGate: false)
    }

    /// Regression: every age-gated row said "used in recent days", but rules without an explicit
    /// threshold use a ten-minute quiet period. The message told users to wait days for minutes.
    @Test("A rule on the short quiet period does not claim a multi-day wait")
    func quietPeriodWording() {
        #expect(finding(minimumAgeInDays: nil).blockedReason == "Zapisywane przed chwilą")
        #expect(finding(minimumAgeInDays: 0).blockedReason == "Zapisywane przed chwilą")
    }

    @Test("A rule with an explicit day threshold reports that threshold")
    func dayThresholdWording() {
        #expect(finding(minimumAgeInDays: 30).blockedReason == "Używane w ostatnich 30 dniach")
    }
}

@Suite("ProcessGuard")
struct ProcessGuardTests {

    private struct StubInspector: ProcessInspector {
        let result: ProcessSnapshot
        func snapshot() -> ProcessSnapshot { result }
    }

    private let chrome = ProcessMatcher(
        kind: .bundleIdentifier, value: "com.google.Chrome", displayName: "Google Chrome")
    private let docker = ProcessMatcher(
        kind: .executablePath, value: "/Applications/Docker.app/", displayName: "Docker")

    private func guardWith(bundles: Set<String> = [], paths: [String] = []) -> ProcessGuard {
        ProcessGuard(
            inspector: StubInspector(
                result: ProcessSnapshot(bundleIdentifiers: bundles, executablePaths: paths)))
    }

    @Test("A running GUI application blocks its rule")
    func runningBundleBlocks() {
        let sut = guardWith(bundles: ["com.google.Chrome", "com.apple.finder"])
        #expect(sut.blockers(among: [chrome]) == [chrome])
    }

    @Test("A quit application does not block")
    func quitBundleAllows() {
        #expect(guardWith(bundles: ["com.apple.finder"]).blockers(among: [chrome]).isEmpty)
    }

    @Test("A daemon is matched by executable path prefix")
    func daemonPathBlocks() {
        let sut = guardWith(paths: ["/Applications/Docker.app/Contents/MacOS/Docker Desktop"])
        #expect(sut.blockers(among: [docker]) == [docker])
    }

    @Test("A similarly named path outside the prefix does not block")
    func unrelatedPathAllows() {
        let sut = guardWith(paths: ["/Applications/Docker Compose Helper"])
        #expect(sut.blockers(among: [docker]).isEmpty)
    }

    @Test("Bundle identifiers are matched exactly, never by substring")
    func exactBundleMatch() {
        let sut = guardWith(bundles: ["com.google.Chrome.helper"])
        #expect(sut.blockers(among: [chrome]).isEmpty)
    }

    @Test("Every blocker is reported so the UI can name them all")
    func allBlockersReported() {
        let sut = guardWith(
            bundles: ["com.google.Chrome"],
            paths: ["/Applications/Docker.app/Contents/MacOS/Docker Desktop"])
        #expect(sut.blockers(among: [chrome, docker]).count == 2)
    }

    @Test("A rule with no requirements is never blocked")
    func noRequirements() {
        #expect(guardWith(bundles: ["com.google.Chrome"]).blockers(among: []).isEmpty)
    }

    // MARK: - Regression: guards that silently never fire

    /// An `executablePath` matcher matches by prefix. A value like "/biome" that is not
    /// itself an absolute path to the binary matches nothing, so the rule looks guarded and
    /// is not. Both shipped daemon guards had this bug.
    @Test("A non-prefix executablePath value matches nothing — the catalog must reject it")
    func nonPrefixExecutablePathIsDead() {
        let bad = ProcessMatcher(kind: .executablePath, value: "/biome", displayName: "Biome")
        let sut = guardWith(paths: ["/opt/homebrew/bin/biome"])
        #expect(sut.blockers(among: [bad]).isEmpty, "documents the trap this rule fell into")
    }

    @Test("executableName matches the binary regardless of where it is installed")
    func executableNameMatchesAnywhere() {
        let biome = ProcessMatcher(kind: .executableName, value: "biome", displayName: "Biome")
        for path in [
            "/opt/homebrew/bin/biome",
            "/Users/x/project/node_modules/@biomejs/cli-darwin-arm64/biome",
        ] {
            #expect(guardWith(paths: [path]).blockers(among: [biome]) == [biome])
        }
    }

    /// Apple ships `biomed` and `BiomeAgent`, unrelated system daemons. A substring match
    /// would hit them and block the rule forever.
    @Test("executableName does not match a similarly named system daemon")
    func executableNameIsExact() {
        let biome = ProcessMatcher(kind: .executableName, value: "biome", displayName: "Biome")
        let sut = guardWith(paths: [
            "/System/Library/PrivateFrameworks/BiomeStreams.framework/Support/biomed",
            "/usr/libexec/biometrickitd",
        ])
        #expect(sut.blockers(among: [biome]).isEmpty)
    }

    /// A Gradle daemon's executable is `java`, indistinguishable from any other JVM.
    @Test("commandLine identifies a JVM daemon that the executable path cannot")
    func commandLineMatchesJVMDaemon() {
        let gradle = ProcessMatcher(
            kind: .commandLine, value: "GradleDaemon", displayName: "demon Gradle")

        let running = ProcessGuard(
            inspector: StubInspector(
                result: ProcessSnapshot(
                    executablePaths: ["/opt/homebrew/opt/openjdk@17/bin/java"],
                    commandLines: [
                        "/opt/homebrew/opt/openjdk@17/bin/java -cp gradle-launcher.jar "
                            + "org.gradle.launcher.daemon.bootstrap.GradleDaemon 9.6.1"
                    ])))
        #expect(running.blockers(among: [gradle]) == [gradle])

        let unrelatedJava = ProcessGuard(
            inspector: StubInspector(
                result: ProcessSnapshot(
                    executablePaths: ["/Users/x/.vscode/extensions/redhat.java/jre/bin/java"],
                    commandLines: ["/Users/x/.vscode/extensions/redhat.java/jre/bin/java -jar lsp"])
            ))
        #expect(unrelatedJava.blockers(among: [gradle]).isEmpty)
    }
}
