import AppKit

/// Thin wrapper over the one piece of AppKit the core needs. Kept isolated so the rest of
/// `SafeStorageCore` stays free of UI framework types and remains testable headlessly.
enum WorkspaceBridge {

    static func runningBundleIdentifiers() -> Set<String> {
        // Apple: this property is safe to read from any thread and returns atomically.
        // Callers should observe it rather than poll — see StatusItemController.
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }
}
