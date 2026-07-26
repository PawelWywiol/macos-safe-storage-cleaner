import Foundation
import Testing

@testable import SafeStorageCore

/// Exercises the real `FileManager.trashItem` rather than a stub, because the stub proves the
/// executor's logic and nothing about the system API. Every test cleans up after itself, so
/// nothing is left behind in the user's Trash.
@Suite("TrashRemover", .serialized)
struct TrashRemoverTests {

    /// Removes the item from the Trash so running the suite does not accumulate junk.
    private func purge(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    @Test("Moves a real file to the Trash and reports where it landed")
    func movesFileToTrash() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let file = try tree.file("doomed.bin", bytes: 32)

        let trashed = try TrashRemover().trash(file)
        defer { purge(trashed) }

        #expect(!FileManager.default.fileExists(atPath: file.path), "original must be gone")
        #expect(FileManager.default.fileExists(atPath: trashed.path), "must exist in the Trash")
        #expect(trashed.path.contains(".Trash"))
    }

    @Test("Moves a directory with contents")
    func movesDirectory() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let directory = try tree.directory("CacheDir")
        try tree.file("CacheDir/a.bin", bytes: 16)
        try tree.file("CacheDir/nested/b.bin", bytes: 16)

        let trashed = try TrashRemover().trash(directory)
        defer { purge(trashed) }

        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(
            FileManager.default.fileExists(
                atPath: trashed.appendingPathComponent("nested/b.bin").path),
            "contents must travel with the directory")
    }

    /// The returned URL is the only reliable handle: macOS renames on collision, so a second
    /// item of the same name does not land where the caller might assume.
    @Test("A name collision in the Trash is resolved and reported")
    func nameCollisionIsResolved() throws {
        let remover = TrashRemover()

        let firstTree = try TempTree()
        defer { firstTree.cleanup() }
        let first = try firstTree.file("collide.bin", bytes: 8)
        let firstTrashed = try remover.trash(first)
        defer { purge(firstTrashed) }

        let secondTree = try TempTree()
        defer { secondTree.cleanup() }
        let second = try secondTree.file("collide.bin", bytes: 8)
        let secondTrashed = try remover.trash(second)
        defer { purge(secondTrashed) }

        #expect(firstTrashed != secondTrashed, "the second item must not overwrite the first")
        #expect(FileManager.default.fileExists(atPath: firstTrashed.path))
        #expect(FileManager.default.fileExists(atPath: secondTrashed.path))
    }

    @Test("An item can be moved back out of the Trash, which is what undo relies on")
    func canBeRestored() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let file = try tree.file("restore-me.bin", bytes: 64)
        let originalPath = file.path

        let trashed = try TrashRemover().trash(file)
        #expect(!FileManager.default.fileExists(atPath: originalPath))

        try FileManager.default.moveItem(at: trashed, to: URL(fileURLWithPath: originalPath))

        #expect(FileManager.default.fileExists(atPath: originalPath))
        #expect(!FileManager.default.fileExists(atPath: trashed.path))
    }

    @Test("Trashing something that is not there throws rather than succeeding silently")
    func missingItemThrows() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        let ghost = tree.root.appendingPathComponent("never-existed.bin")

        #expect(throws: TrashRemover.Failure.self) {
            try TrashRemover().trash(ghost)
        }
    }
}
