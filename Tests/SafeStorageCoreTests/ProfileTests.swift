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
