import Foundation

@testable import SafeStorageCore

/// Real on-disk fixture. Path-safety logic must be tested against a real filesystem,
/// because symlinks, aliases and volume boundaries cannot be faked in memory.
struct TempTree {
    let root: URL

    init() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("ssc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // NSTemporaryDirectory() sits under /var, which is a symlink to /private/var.
        // realpath gives one unambiguous spelling; Foundation's resolvingSymlinksInPath
        // may strip /private back off again, which is exactly the ambiguity under test.
        root = URL(fileURLWithPath: FilePath.real(base.path) ?? base.path, isDirectory: true)
    }

    @discardableResult
    func directory(_ relativePath: String) throws -> URL {
        let url = root.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    func file(_ relativePath: String, bytes: Int = 0) throws -> URL {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return url
    }

    @discardableResult
    func symlink(_ relativePath: String, to target: URL) throws -> URL {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        return url
    }

    @discardableResult
    func hardlink(_ relativePath: String, to target: URL) throws -> URL {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: target, to: url)
        return url
    }

    func touch(_ url: URL, modified: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }
}
