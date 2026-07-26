import Foundation
import Testing

@testable import SafeStorageCore

@Suite("DirectoryMeasurer")
struct DirectoryMeasurerTests {

    private func measurer(
        root: URL, denying: [String] = []
    ) throws -> (DirectoryMeasurer, PathGuard) {
        let pathGuard = try PathGuard(
            root: root,
            denylist: Denylist(entries: denying.map { .init(path: $0, reason: "test") }),
            firmlinks: FirmlinkBoundaries(paths: [])
        )
        return (DirectoryMeasurer(), pathGuard)
    }

    @Test("Sums the logical size of every file in the tree")
    func sumsLogicalSize() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Cache")
        try tree.file("Cache/a.bin", bytes: 1000)
        try tree.file("Cache/nested/b.bin", bytes: 2000)
        try tree.file("Cache/nested/deep/c.bin", bytes: 500)

        let (sut, pathGuard) = try measurer(root: root)
        let result = sut.measure(root: root, pathGuard: pathGuard)

        #expect(result.logicalSize == 3500)
        #expect(result.fileCount == 3)
        #expect(result.directoryCount == 2)
        #expect(result.allocatedSize >= result.logicalSize)
    }

    @Test("An empty directory measures to nothing without erroring")
    func emptyDirectory() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Cache")

        let (sut, pathGuard) = try measurer(root: root)
        let result = sut.measure(root: root, pathGuard: pathGuard)

        #expect(result.isEmpty)
        #expect(result.logicalSize == 0)
    }

    @Test("A missing root is reported as a refusal, not a crash")
    func missingRoot() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Cache")
        let (sut, pathGuard) = try measurer(root: root)

        let ghost = root.appendingPathComponent("never-installed")
        let result = sut.measure(root: ghost, pathGuard: pathGuard)

        #expect(result.isEmpty)
        #expect(result.refusals["notFound"] == 1)
    }

    @Test("A symlink contributes nothing and its target is not walked")
    func symlinkNotFollowed() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Cache")
        try tree.file("Cache/real.bin", bytes: 100)
        let outside = try tree.directory("Elsewhere")
        try tree.file("Elsewhere/huge.bin", bytes: 100_000)
        try tree.symlink("Cache/door", to: outside)

        let (sut, pathGuard) = try measurer(root: root)
        let result = sut.measure(root: root, pathGuard: pathGuard)

        #expect(result.logicalSize == 100)
        #expect(result.refusals["symbolicLink"] == 1)
    }

    @Test("A hardlinked file is counted once and the result is flagged as an upper bound")
    func hardlinkCountedOnce() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Cache")
        let original = try tree.file("Cache/a.bin", bytes: 4096)
        try tree.hardlink("Cache/b.bin", to: original)

        let (sut, pathGuard) = try measurer(root: root)
        let result = sut.measure(root: root, pathGuard: pathGuard)

        #expect(result.fileCount == 2)
        #expect(result.logicalSize == 4096, "the shared inode must not be counted twice")
        #expect(result.containsMultiLinkedFiles)
    }

    @Test("A denied subtree is skipped without descending into it")
    func deniedSubtreeSkipped() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Cache")
        try tree.file("Cache/keep.bin", bytes: 100)
        let protectedDir = try tree.directory("Cache/LocalHistory")
        try tree.file("Cache/LocalHistory/rev1", bytes: 9000)
        try tree.file("Cache/LocalHistory/deep/rev2", bytes: 9000)

        let (sut, pathGuard) = try measurer(root: root, denying: [protectedDir.path])
        let result = sut.measure(root: root, pathGuard: pathGuard)

        #expect(result.logicalSize == 100)
        #expect(result.refusals["denied"] == 1, "the subtree must be refused once, not per file")
    }

    @Test("Reports the newest modification date in the tree")
    func newestModification() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Cache")
        let old = try tree.file("Cache/old.bin", bytes: 10)
        let recent = try tree.file("Cache/recent.bin", bytes: 10)
        let reference = Date(timeIntervalSince1970: 1_700_000_000)
        try tree.touch(old, modified: reference.addingTimeInterval(-90 * 86_400))
        try tree.touch(recent, modified: reference)

        let (sut, pathGuard) = try measurer(root: root)
        let result = sut.measure(root: root, pathGuard: pathGuard)

        let newest = try #require(result.newestModification)
        #expect(abs(newest.timeIntervalSince(reference)) < 1)
    }

    @Test("Cancellation stops the walk early")
    func cancellation() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let root = try tree.directory("Cache")
        for index in 0..<50 {
            try tree.file("Cache/f\(index).bin", bytes: 1000)
        }

        let (sut, pathGuard) = try measurer(root: root)
        let result = sut.measure(root: root, pathGuard: pathGuard, isCancelled: { true })

        #expect(result.fileCount == 0)
    }
}

@Suite("VolumeStats")
struct VolumeStatsTests {

    @Test("Reads real capacity for the home volume")
    func readsRealVolume() throws {
        let stats = try VolumeStats.current()
        #expect(stats.total > 0)
        #expect(stats.availableNow >= 0)
        #expect(stats.availableForImportantUsage >= 0)
        #expect(stats.used <= stats.total)
        #expect(stats.usedFraction >= 0 && stats.usedFraction <= 1)
    }

    @Test("Purgeable is the gap between the two free-space figures")
    func purgeableIsTheGap() {
        let stats = VolumeStats(
            total: 1000, availableForImportantUsage: 400, availableNow: 250)
        #expect(stats.purgeable == 150)
        #expect(stats.used == 600)
    }

    @Test("Purgeable never goes negative when the figures invert")
    func purgeableClamped() {
        let stats = VolumeStats(
            total: 1000, availableForImportantUsage: 200, availableNow: 300)
        #expect(stats.purgeable == 0)
    }
}
