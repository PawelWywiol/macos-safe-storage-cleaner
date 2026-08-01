import Foundation
import Observation

/// What the app did, in order, with reasons.
///
/// The panel is transient — it closes the moment focus moves — so a failure that is only shown
/// in the report footer is a failure the user cannot read twice. This survives both the panel
/// and the process.
@MainActor
@Observable
public final class ActivityLog {

    public enum Level: String, Sendable {
        case info = "INFO"
        case warning = "UWAGA"
        case error = "BŁĄD"
    }

    public struct Entry: Identifiable, Sendable {
        public let id = UUID()
        public let date: Date
        public let level: Level
        public let message: String
    }

    /// Enough to cover several cleanups; old lines are worth less than a file that stays small.
    private static let limit = 500

    private let url: URL
    public private(set) var entries: [Entry] = []

    public var hasProblems: Bool { entries.contains { $0.level != .info } }

    public init(url: URL = ActivityLog.defaultURL()) {
        self.url = url
        entries = Self.read(from: url)
    }

    public static func defaultURL() -> URL {
        if let override = ProcessInfo.processInfo.environment["SAFE_STORAGE_LOG"] {
            return URL(fileURLWithPath: override)
        }
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return
            base
            .appendingPathComponent("SafeStorageCleaner", isDirectory: true)
            .appendingPathComponent("activity.log")
    }

    public func info(_ message: String) { append(.info, message) }
    public func warning(_ message: String) { append(.warning, message) }
    public func error(_ message: String) { append(.error, message) }

    /// The whole log as text, for pasting into a bug report.
    public var plainText: String {
        let formatter = ISO8601DateFormatter()
        return
            entries
            .map { "\(formatter.string(from: $0.date))  \($0.level.rawValue)  \($0.message)" }
            .joined(separator: "\n")
    }

    public func clear() {
        entries = []
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Storage

    /// Line-per-entry plain text, rewritten whole. At 500 short lines the file is tens of
    /// kilobytes, so trimming the oldest entries costs less than the bookkeeping that appending
    /// in place and truncating separately would need — and the file is readable in any editor.
    private func append(_ level: Level, _ message: String) {
        let flattened =
            message
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
        entries.append(Entry(date: Date(), level: level, message: flattened))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        persist()
    }

    private func persist() {
        let formatter = ISO8601DateFormatter()
        let text =
            entries
            .map { "\(formatter.string(from: $0.date))\t\($0.level.rawValue)\t\($0.message)" }
            .joined(separator: "\n")
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data((text + "\n").utf8).write(to: url, options: .atomic)
    }

    /// A log that cannot be parsed is not worth failing over: an unreadable line is dropped and
    /// the app starts with whatever else was there.
    private static func read(from url: URL) -> [Entry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let formatter = ISO8601DateFormatter()
        return
            text
            .split(separator: "\n")
            .suffix(limit)
            .compactMap { line in
                let parts = line.split(
                    separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3, let date = formatter.date(from: String(parts[0])),
                    let level = Level(rawValue: String(parts[1]))
                else { return nil }
                return Entry(date: date, level: level, message: String(parts[2]))
            }
    }
}
