import Foundation
import Testing

@testable import SafeStorageCore

@Suite("Denylist")
struct DenylistTests {

    private func list(_ paths: String...) -> Denylist {
        Denylist(entries: paths.map { .init(path: $0, reason: "test") })
    }

    @Test("Exact match is blocked in both modes", arguments: Denylist.Mode.allCases)
    func exactMatch(mode: Denylist.Mode) {
        let denylist = list("/Users/x/Library/Keychains")
        #expect(denylist.violation(for: "/Users/x/Library/Keychains", mode: mode) != nil)
    }

    @Test(
        "Descendant of a denied path is blocked in both modes",
        arguments: Denylist.Mode.allCases)
    func descendantBlocked(mode: Denylist.Mode) {
        let denylist = list("/Users/x/Library/Keychains")
        #expect(
            denylist.violation(for: "/Users/x/Library/Keychains/login.keychain-db", mode: mode)
                != nil)
    }

    /// Deleting `~/Library` would take `~/Library/Keychains` with it, so deletion must refuse.
    /// Scanning `~/Library` is harmless as long as the walk skips the denied subtree, so
    /// traversal must allow it — otherwise a single deep denylist entry would make its whole
    /// branch unscannable.
    @Test("Ancestor of a denied path blocks deletion but not traversal")
    func ancestorAsymmetry() {
        let denylist = list("/Users/x/Library/Caches/AndroidStudio/LocalHistory")

        #expect(denylist.violation(for: "/Users/x/Library/Caches", mode: .deletion) != nil)
        #expect(denylist.violation(for: "/Users/x/Library/Caches", mode: .traversal) == nil)
    }

    @Test("Root is never deletable once anything is protected")
    func rootIsUndeletable() {
        let denylist = list("/Users/x/Library/Keychains")
        #expect(denylist.violation(for: "/", mode: .deletion) != nil)
    }

    @Test(
        "Sibling with a shared string prefix is not blocked",
        arguments: Denylist.Mode.allCases)
    func siblingPrefixAllowed(mode: Denylist.Mode) {
        let denylist = list("/Users/x/Library/Keychains")
        #expect(denylist.violation(for: "/Users/x/Library/KeychainsBackup", mode: mode) == nil)
        #expect(denylist.violation(for: "/Users/x/Library/Caches", mode: mode) == nil)
    }

    @Test("Trailing slashes and relative components do not defeat the check")
    func normalizationIsApplied() {
        let denylist = list("/Users/x/Library/Keychains/")
        for candidate in [
            "/Users/x/Library/Keychains",
            "/Users/x/Library/./Keychains",
            "/Users/x/Library/Caches/../Keychains",
            "/Users/x/Library/Keychains//",
        ] {
            #expect(
                denylist.violation(for: candidate, mode: .traversal) != nil,
                "'\(candidate)' slipped past the denylist")
        }
    }

    @Test("Tilde in a denylist entry is expanded")
    func tildeExpanded() {
        let denylist = list("~/Library/Keychains")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(denylist.violation(for: "\(home)/Library/Keychains", mode: .traversal) != nil)
    }

    @Test("The violation carries a reason so the UI can explain the refusal")
    func reasonIsSurfaced() {
        let denylist = Denylist(entries: [.init(path: "/a/b", reason: "iCloud data")])
        #expect(denylist.violation(for: "/a/b/c", mode: .traversal)?.reason == "iCloud data")
    }

    /// Scoping is a performance optimization on a safety check, which is the most dangerous
    /// kind. These tests exist to make sure it never drops an entry that would have matched.
    @Test("Scoping keeps every entry that could match under the root")
    func scopingKeepsRelevantEntries() {
        let denylist = list(
            "/a/b/protected", "/a/b", "/a", "/a/other/protected", "/completely/elsewhere")
        let scoped = denylist.scopedToTraversal(under: "/a/b")

        #expect(scoped.violation(for: "/a/b/protected", mode: .traversal) != nil)
        #expect(
            scoped.violation(for: "/a/b/anything", mode: .traversal) != nil, "'/a/b' covers all")
    }

    @Test("Scoping drops entries that cannot match, and the result agrees with the full list")
    func scopingMatchesFullList() {
        let denylist = list("/a/b/protected", "/x/y/other", "/completely/elsewhere")
        let scoped = denylist.scopedToTraversal(under: "/a/b")

        #expect(scoped.entries.count == 1)
        for candidate in ["/a/b/protected/deep", "/a/b/fine", "/a/b"] {
            #expect(
                (scoped.violation(for: candidate, mode: .traversal) == nil)
                    == (denylist.violation(for: candidate, mode: .traversal) == nil),
                "scoped and full list disagree on '\(candidate)'")
        }
    }

    @Test("Scoping survives glob patterns in the entry")
    func scopingWithGlobs() {
        let denylist = list("/Caches/AndroidStudio*/LocalHistory")
        let scoped = denylist.scopedToTraversal(under: "/Caches/AndroidStudio2025.3.2")

        #expect(scoped.entries.count == 1, "the glob entry must survive scoping")
        #expect(
            scoped.violation(for: "/Caches/AndroidStudio2025.3.2/LocalHistory", mode: .traversal)
                != nil)
    }

    @Test("Scoping to an unrelated root yields an empty list")
    func scopingUnrelatedRoot() {
        let denylist = list("/a/b/protected")
        #expect(denylist.scopedToTraversal(under: "/totally/different").entries.isEmpty)
    }

    @Test(
        "Bundled denylist covers the paths that must never be touched",
        arguments: [
            "Mobile Documents", "CloudStorage", "Keychains", "Mail", "Photos",
            "Messages", "Contacts", "Safari", "Autosave Information", ".ssh",
        ])
    func bundledCoversCriticalPaths(fragment: String) throws {
        let denylist = try Denylist.bundled()
        #expect(
            denylist.entries.contains { $0.path.contains(fragment) },
            "bundled denylist is missing an entry containing '\(fragment)'")
    }

    @Test(
        "Bundled denylist protects the user's own document folders",
        arguments: ["Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music"])
    func bundledProtectsHome(folder: String) throws {
        let denylist = try Denylist.bundled()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(denylist.violation(for: "\(home)/\(folder)/anything", mode: .traversal) != nil)
    }

    @Test("Bundled denylist protects the caches that are secretly user data")
    func bundledProtectsCacheLookalikes() throws {
        let denylist = try Denylist.bundled()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let traps = [
            "\(home)/Library/Caches/Google/AndroidStudio2025.3.2/LocalHistory",
            "\(home)/Library/Application Support/Code/User/History",
            "\(home)/Library/Application Support/Code/Backups",
            "\(home)/Library/Application Support/Claude",
            "\(home)/.claude",
            "\(home)/.android/avd",
            "\(home)/.local/share/uv",
            "\(home)/.vscode/extensions",
        ]
        for trap in traps {
            #expect(
                denylist.violation(for: trap, mode: .traversal) != nil,
                "'\(trap)' is not protected")
        }
    }
}
