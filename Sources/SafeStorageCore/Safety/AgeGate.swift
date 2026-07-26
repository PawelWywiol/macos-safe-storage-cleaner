import Foundation

/// Refuses items that were modified too recently.
///
/// The threshold is deliberately short by default. The gate is compared against the *newest*
/// file anywhere in the target, so a multi-day threshold would permanently disqualify every
/// cache a developer actually uses — `~/.cache/uv` and the pnpm store are written daily, and
/// blocking them forever would make the app useless rather than safe.
///
/// What this gate is really for is the window the process guard cannot see: a helper process
/// that has already exited but whose data is still being written or read. Minutes cover that.
/// Rules where genuine staleness matters set `minimumAgeInDays` themselves.
public struct AgeGate: Sendable, Equatable {

    /// Long enough that anything mid-write is finished, short enough not to block daily caches.
    public static let defaultQuietPeriodInMinutes = 10

    public let minimumAge: TimeInterval

    public init(minimumAgeInMinutes minutes: Int = defaultQuietPeriodInMinutes) {
        self.minimumAge = TimeInterval(max(0, minutes)) * 60
    }

    public init(minimumAgeInDays days: Int) {
        self.minimumAge = TimeInterval(max(0, days)) * 86_400
    }

    /// An unknown modification date is treated as too recent. Not being able to tell how old
    /// something is, is not a reason to delete it.
    public func permits(modifiedAt: Date?, now: Date = Date()) -> Bool {
        guard minimumAge > 0 else { return true }
        guard let modifiedAt else { return false }
        return now.timeIntervalSince(modifiedAt) >= minimumAge
    }
}
