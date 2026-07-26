import Foundation
import Testing

@testable import SafeStorageCore

@Suite("PathGuard")
struct PathGuardTests {

    private func makeGuard(root: URL, denying: [String] = []) throws -> PathGuard {
        try PathGuard(
            root: root,
            denylist: Denylist(entries: denying.map { .init(path: $0, reason: "test") }),
            firmlinks: FirmlinkBoundaries(paths: [])
        )
    }

    // MARK: - Root validation

    @Test("A non-existent root is rejected at construction")
    func missingRootRejected() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        #expect(throws: PathGuard.SetupError.self) {
            try makeGuard(root: tree.root.appendingPathComponent("nope"))
        }
    }

    @Test("A file used as a root is rejected at construction")
    func fileRootRejected() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let file = try tree.file("a.txt", bytes: 1)
        #expect(throws: PathGuard.SetupError.self) { try makeGuard(root: file) }
    }

    @Test("A root that is itself denied is rejected at construction")
    func deniedRootRejected() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let cache = try tree.directory("Caches")
        #expect(throws: PathGuard.SetupError.self) {
            try makeGuard(root: cache, denying: [cache.path])
        }
    }

    // MARK: - Containment

    @Test("A file inside the root is allowed")
    func insideRootAllowed() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Caches")
        let file = try tree.file("Caches/deep/nested/a.bin", bytes: 8)
        #expect(try makeGuard(root: root).check(file) == nil)
    }

    @Test("The root itself is allowed")
    func rootItselfAllowed() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Caches")
        #expect(try makeGuard(root: root).check(root) == nil)
    }

    @Test("A sibling of the root is rejected")
    func siblingRejected() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Caches")
        let outside = try tree.file("Documents/secret.txt", bytes: 4)
        #expect(try makeGuard(root: root).check(outside) == .outsideRoot)
    }

    @Test("A directory whose name merely extends the root's name is rejected")
    func prefixSiblingRejected() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Caches")
        let lookalike = try tree.file("CachesBackup/a.txt", bytes: 4)
        #expect(try makeGuard(root: root).check(lookalike) == .outsideRoot)
    }

    @Test(
        "Relative components that climb out of the root are rejected",
        arguments: ["../Documents/secret.txt", "deep/../../Documents/secret.txt", "../.."])
    func traversalEscapeRejected(relative: String) throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Caches")
        try tree.file("Documents/secret.txt", bytes: 4)
        let escape = root.appendingPathComponent(relative)
        #expect(try makeGuard(root: root).check(escape) == .outsideRoot)
    }

    // MARK: - Links

    @Test("A symlink inside the root is rejected rather than followed")
    func symlinkRejected() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Caches")
        let target = try tree.file("Documents/secret.txt", bytes: 4)
        let link = try tree.symlink("Caches/link", to: target)

        #expect(try makeGuard(root: root).check(link) == .symbolicLink)
        // The target must survive: rejecting the link must never touch what it points at.
        #expect(FileManager.default.fileExists(atPath: target.path))
    }

    @Test("A symlink pointing inside the root is still rejected")
    func innocentSymlinkAlsoRejected() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Caches")
        let target = try tree.file("Caches/real.bin", bytes: 4)
        let link = try tree.symlink("Caches/link", to: target)
        #expect(try makeGuard(root: root).check(link) == .symbolicLink)
    }

    @Test("A path reached through a symlinked parent is rejected")
    func symlinkedParentRejected() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Caches")
        let outsideDir = try tree.directory("Documents")
        try tree.file("Documents/secret.txt", bytes: 4)
        try tree.symlink("Caches/door", to: outsideDir)

        let through = root.appendingPathComponent("door/secret.txt")
        let verdict = try makeGuard(root: root).check(through)
        #expect(verdict == .outsideRoot || verdict == .symbolicLink)
    }

    @Test("A Finder alias file is rejected")
    func aliasRejected() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Caches")
        let target = try tree.file("Documents/secret.txt", bytes: 4)
        let alias = root.appendingPathComponent("alias")
        let data = try target.bookmarkData(options: .suitableForBookmarkFile)
        try URL.writeBookmarkData(data, to: alias)

        #expect(try makeGuard(root: root).check(alias) == .aliasFile)
    }

    @Test("A hardlink is allowed but reported, because removing it may free nothing")
    func hardlinkAllowed() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Caches")
        let original = try tree.file("Caches/a.bin", bytes: 16)
        let link = try tree.hardlink("Caches/b.bin", to: original)
        #expect(try makeGuard(root: root).check(link) == nil)
    }

    // MARK: - Denylist and firmlinks

    @Test("A denied descendant is rejected even though it sits inside the root")
    func deniedDescendantRejected() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Caches")
        let protected = try tree.directory("Caches/LocalHistory")
        try tree.file("Caches/LocalHistory/rev1", bytes: 4)

        let sut = try makeGuard(root: root, denying: [protected.path])
        #expect(sut.check(protected) == .denied(reason: "test"))
        #expect(sut.check(protected.appendingPathComponent("rev1")) == .denied(reason: "test"))
        // Its sibling stays available.
        #expect(sut.check(try tree.file("Caches/ok.bin", bytes: 4)) == nil)
    }

    @Test("A firmlink boundary inside the root is refused")
    func firmlinkBoundaryRefused() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Caches")
        let grafted = try tree.directory("Caches/grafted")

        let sut = try PathGuard(
            root: root,
            denylist: Denylist(entries: []),
            firmlinks: FirmlinkBoundaries(paths: [grafted.path])
        )
        #expect(sut.check(grafted) == .volumeBoundary)
    }

    // MARK: - Existence

    @Test("A path that does not exist is reported as missing, not as an error")
    func missingIsNotFound() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Caches")
        let ghost = root.appendingPathComponent("never-installed-app")
        #expect(try makeGuard(root: root).check(ghost) == .notFound)
    }
}
