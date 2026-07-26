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
}
