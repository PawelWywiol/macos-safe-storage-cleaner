import Foundation

/// Detects whether the app has been granted Full Disk Access.
///
/// This matters for correctness, not just features: without it several roots — notably
/// `~/Library/Containers` and `~/Library/Safari` — return nothing rather than an error, so the
/// app would quietly under-report how much space is reclaimable and the user would have no
/// idea why the numbers look wrong.
public enum FullDiskAccess {

    /// Paths macOS gates behind Full Disk Access. Reading any of them succeeds only when the
    /// permission has been granted; failure is silent and indistinguishable from "empty".
    private static let probes = [
        "~/Library/Safari",
        "~/Library/Application Support/com.apple.TCC",
    ]

    public static var isGranted: Bool {
        probes.contains { probe in
            let path = FilePath.lexical(probe)
            guard FilePath.existsWithoutFollowingLinks(path) else { return false }
            return (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil
        }
    }

    /// Deep link to the exact settings pane, so the user is not sent hunting.
    /// Falls back to the Privacy root if the deep link ever stops parsing.
    public static var settingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
            ?? URL(fileURLWithPath: "/System/Library/PreferencePanes/Security.prefPane")
    }
}
