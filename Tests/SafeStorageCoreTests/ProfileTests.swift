import Foundation
import Testing

@testable import SafeStorageCore

@Suite("Cleanup profiles")
struct ProfileTests {

    /// A profile is a saved selection, and selections go stale. A rule that was renamed or
    /// withdrawn between releases must disappear from the profile rather than survive as an
    /// identifier that now means nothing — or worse, means something else.
    @Test("Identifiers the catalogs no longer contain are dropped on load")
    func unknownIdentifiersAreDropped() {
        let profile = CleanupProfile(
            name: "Stary", ruleIDs: ["kept", "gone"], sweepIDs: ["node", "removed"])

        let validated = profile.validated(ruleIDs: ["kept"], sweepIDs: ["node"])

        #expect(validated.ruleIDs == ["kept"])
        #expect(validated.sweepIDs == ["node"])
    }

    @Test("The age threshold is clamped to a sane range")
    func ageIsClamped() {
        #expect(
            CleanupProfile(name: "x", minimumProjectAgeInDays: -5)
                .validated(ruleIDs: [], sweepIDs: []).minimumProjectAgeInDays == 0)
        #expect(
            CleanupProfile(name: "x", minimumProjectAgeInDays: 9_999)
                .validated(ruleIDs: [], sweepIDs: []).minimumProjectAgeInDays == 365)
    }

    @Test("Duplicate folders collapse to one")
    func rootsAreDeduplicated() {
        let profile = CleanupProfile(
            name: "x", projectRoots: ["~/code", "~/code/", "~/code/../code"])
        #expect(profile.validated(ruleIDs: [], sweepIDs: []).projectRoots.count == 1)
    }

    @Test("Profiles survive a round trip through the store")
    func roundTrip() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let store = ProfileStore(url: tree.root.appendingPathComponent("profiles.json"))

        let profile = CleanupProfile(
            name: "Praca", ruleIDs: ["a"], projectRoots: ["/h/code"], sweepIDs: ["node"],
            minimumProjectAgeInDays: 7)
        try store.save([profile])

        let loaded = store.load(knownRuleIDs: ["a"], knownSweepIDs: ["node"])
        #expect(loaded == [profile])
    }

    /// First run and a corrupted file are the same situation from the user's side: they should
    /// end up with a working app and an empty list, not an error dialog.
    @Test("A missing or unreadable file yields an empty list")
    func unreadableFileIsEmpty() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }

        let missing = ProfileStore(url: tree.root.appendingPathComponent("absent.json"))
        #expect(missing.load(knownRuleIDs: [], knownSweepIDs: []).isEmpty)

        let corrupt = tree.root.appendingPathComponent("corrupt.json")
        try Data("{ not json".utf8).write(to: corrupt)
        #expect(ProfileStore(url: corrupt).load(knownRuleIDs: [], knownSweepIDs: []).isEmpty)
    }
}

/// The step where a saved list of identifiers becomes a list of directories to delete.
@Suite("Profile planner")
struct ProfilePlannerTests {

    private let catalog = SweepCatalog(targets: [
        SweepTarget(
            id: "node", label: "node_modules", ecosystem: "Node", relativePath: "node_modules",
            markers: ["package.json"], tier: .caveat, reclaims: "deps",
            source: "https://example.com")
    ])

    private func finding(id: String, blocked: Bool = false, bytes: Int64 = 1000) -> Finding {
        var measurement = DirectoryMeasurer.Measurement()
        measurement.allocatedSize = bytes
        measurement.fileCount = 1
        let rule = Rule(
            id: id, app: "A", title: id, tier: .safe, detect: "/tmp",
            action: .init(kind: .removeContents, path: "/tmp/\(id)"),
            reclaims: "n/a", source: "https://example.com")
        return Finding(
            rule: rule, paths: ["/tmp/\(id)"], measurement: measurement,
            blockers: blocked
                ? [.init(kind: .bundleIdentifier, value: "com.x", displayName: "X")]
                : [],
            passesAgeGate: true)
    }

    private func sweepResult(modified: Date?, bytes: Int64 = 2000) -> SweepResult {
        var measurement = DirectoryMeasurer.Measurement()
        measurement.allocatedSize = bytes
        measurement.fileCount = 1
        measurement.newestModification = modified
        return SweepResult(
            root: "/h/code", rejection: nil, projectCount: 1,
            candidates: [
                SweepCandidate(
                    targetID: "node", projectPath: "/h/code/app",
                    path: "/h/code/app/node_modules", measurement: measurement)
            ],
            wasTruncated: false)
    }

    @Test("Only the profile's own rules are planned, and only actionable ones")
    func selectsActionableRules() {
        let profile = CleanupProfile(name: "P", ruleIDs: ["a", "blocked"])
        let plan = ProfilePlanner.plan(
            for: profile,
            findings: [finding(id: "a"), finding(id: "blocked", blocked: true), finding(id: "b")],
            sweeps: [:], catalog: catalog)

        #expect(plan.findings.map(\.id) == ["a"])
        #expect(plan.reclaimableBytes == 1000)
    }

    /// The threshold belongs to the profile, so the same swept folder must be included for one
    /// profile and excluded for another looking at it on the same scan.
    @Test("The profile's age threshold decides which candidates survive")
    func ageThresholdIsPerProfile() {
        let now = Date()
        let sweeps = ["/h/code": sweepResult(modified: now.addingTimeInterval(-2 * 86_400))]

        let eager = CleanupProfile(
            name: "teraz", projectRoots: ["/h/code"], sweepIDs: ["node"],
            minimumProjectAgeInDays: 0)
        let patient = CleanupProfile(
            name: "za tydzień", projectRoots: ["/h/code"], sweepIDs: ["node"],
            minimumProjectAgeInDays: 7)

        #expect(
            ProfilePlanner.plan(
                for: eager, findings: [], sweeps: sweeps, catalog: catalog, now: now
            ).sweeps.count == 1)
        #expect(
            ProfilePlanner.plan(
                for: patient, findings: [], sweeps: sweeps, catalog: catalog, now: now
            ).sweeps.isEmpty)
    }

    @Test("A candidate whose target left the catalog is dropped, not acted on")
    func unknownTargetIsDropped() {
        let profile = CleanupProfile(
            name: "P", projectRoots: ["/h/code"], sweepIDs: ["node"])
        let plan = ProfilePlanner.plan(
            for: profile, findings: [], sweeps: ["/h/code": sweepResult(modified: nil)],
            catalog: SweepCatalog(targets: []))

        #expect(plan.sweeps.isEmpty)
    }

    @Test("A folder wanted by two profiles is swept once, for the union of both")
    func sweepWorkIsUnioned() {
        let work = ProfilePlanner.sweepWork(for: [
            CleanupProfile(name: "A", projectRoots: ["/h/code"], sweepIDs: ["node"]),
            CleanupProfile(name: "B", projectRoots: ["/h/code", "/h/lab"], sweepIDs: ["next"]),
            CleanupProfile(name: "C", projectRoots: ["/h/code"], sweepIDs: []),
        ])

        #expect(work["/h/code"] == ["node", "next"])
        #expect(work["/h/lab"] == ["next"])
        #expect(work.count == 2)
    }
}
