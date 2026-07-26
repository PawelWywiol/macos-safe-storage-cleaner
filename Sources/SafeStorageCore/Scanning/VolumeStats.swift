import Foundation

/// Capacity of the volume the user actually cares about.
///
/// Finder and `df` disagree on APFS, and the difference is not a rounding error: Finder counts
/// space the system would purge on demand (Time Machine local snapshots, evictable iCloud
/// files) as free, while `df` does not. Showing only one number makes the app look wrong; the
/// app shows both and explains the gap instead of pretending it can reclaim it.
public struct VolumeStats: Sendable, Equatable {

    /// Total bytes on the volume.
    public let total: Int64
    /// What Finder calls free — includes space macOS would purge if something needed it.
    public let availableForImportantUsage: Int64
    /// What is free right now, without counting on any purge. Matches `df` closely.
    public let availableNow: Int64

    public init(total: Int64, availableForImportantUsage: Int64, availableNow: Int64) {
        self.total = total
        self.availableForImportantUsage = availableForImportantUsage
        self.availableNow = availableNow
    }

    /// Space macOS reports as reclaimable-on-demand. There is no public API to enumerate or
    /// free it, so this is shown for explanation only and never offered as a cleanup target.
    public var purgeable: Int64 { max(0, availableForImportantUsage - availableNow) }

    public var used: Int64 { max(0, total - availableForImportantUsage) }

    public var usedFraction: Double {
        total > 0 ? Double(used) / Double(total) : 0
    }

    public enum Error: Swift.Error, Equatable {
        case unavailable(String)
    }

    public static func current(
        for url: URL = URL(fileURLWithPath: NSHomeDirectory())
    ) throws
        -> VolumeStats
    {
        let values = try url.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ])
        guard let total = values.volumeTotalCapacity else {
            throw Error.unavailable(url.path)
        }
        let important = values.volumeAvailableCapacityForImportantUsage
        let plain = values.volumeAvailableCapacity

        return VolumeStats(
            total: Int64(total),
            availableForImportantUsage: important ?? Int64(plain ?? 0),
            availableNow: Int64(plain ?? Int(important ?? 0))
        )
    }
}
