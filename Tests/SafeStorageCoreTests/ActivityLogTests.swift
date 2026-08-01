import Foundation
import Testing

@testable import SafeStorageCore

@MainActor
@Suite("ActivityLog")
struct ActivityLogTests {

    private func temporaryURL() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("safe-storage-log-\(UUID().uuidString)")
            .appendingPathComponent("activity.log")
    }

    @Test("Survives a restart: entries reload from disk in order")
    func roundTrip() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let first = ActivityLog(url: url)
        first.info("skan")
        first.error("kod 1: Cannot connect to the Docker daemon")

        let reloaded = ActivityLog(url: url)
        #expect(
            reloaded.entries.map(\.message) == [
                "skan", "kod 1: Cannot connect to the Docker daemon",
            ])
        #expect(reloaded.entries.map(\.level) == [.info, .error])
    }

    @Test("A missing file is an empty log, not an error")
    func missingFile() {
        #expect(ActivityLog(url: temporaryURL()).entries.isEmpty)
    }

    @Test("Clearing empties the log and removes the file")
    func clear() {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let log = ActivityLog(url: url)
        log.info("coś")
        log.clear()

        #expect(log.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(ActivityLog(url: url).entries.isEmpty)
    }

    /// The log must not become the thing that fills the disk of a disk cleaner.
    @Test("Drops the oldest entries past the limit")
    func trims() {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let log = ActivityLog(url: url)
        for index in 1...520 { log.info("wpis \(index)") }

        #expect(log.entries.count == 500)
        #expect(log.entries.first?.message == "wpis 21")
        #expect(ActivityLog(url: url).entries.count == 500)
    }

    /// Tabs are the field separator, so a message containing one would silently split a line
    /// into the wrong columns and the entry would vanish on reload.
    @Test("Flattens newlines and tabs so a multi-line error still reloads")
    func flattensSeparators() {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let log = ActivityLog(url: url)
        log.error("kod 1:\nERROR:\tnie działa")

        #expect(log.entries.first?.message == "kod 1: ERROR: nie działa")
        #expect(ActivityLog(url: url).entries.count == 1)
    }

    @Test("A corrupted line is skipped, the rest of the log still loads")
    func toleratesCorruption() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("nonsens\n2026-08-01T10:00:00Z\tINFO\tdobra linia\n".utf8).write(to: url)

        #expect(ActivityLog(url: url).entries.map(\.message) == ["dobra linia"])
    }

    @Test("hasProblems is true only once something went wrong")
    func problems() {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let log = ActivityLog(url: url)
        log.info("wszystko dobrze")
        #expect(!log.hasProblems)
        log.warning("pominięto")
        #expect(log.hasProblems)
    }
}
