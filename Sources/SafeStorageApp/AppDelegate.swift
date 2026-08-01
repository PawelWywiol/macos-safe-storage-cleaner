import AppKit
import Foundation
import SafeStorageCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private var model: AppModel?
    private var statusItem: StatusItemController?
    private var scheduler: NSBackgroundActivityScheduler?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Agent app: no Dock icon, no menu bar menu of its own.
        NSApp.setActivationPolicy(.accessory)

        let model: AppModel
        do {
            model = try AppModel()
        } catch {
            presentFatal(error)
            return
        }

        self.model = model
        statusItem = StatusItemController(model: model)
        model.log.info(
            "Uruchomiono aplikację "
                + "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")")

        Task { await model.scan() }
        startBackgroundScanning(for: model)
    }

    /// Periodic rescan, scheduled by the system rather than by a timer.
    ///
    /// `NSBackgroundActivityScheduler` lets macOS pick the moment based on energy, thermal
    /// and CPU conditions — Apple names "data maintenance" and "intervals of 10 minutes or
    /// more" as exactly this class of work. A repeating `Timer` would fire on battery, under
    /// thermal pressure, and in Low Power Mode.
    private func startBackgroundScanning(for model: AppModel) {
        let scheduler = NSBackgroundActivityScheduler(
            identifier: "dev.pawelwywiol.SafeStorageCleaner.scan")
        scheduler.repeats = true
        scheduler.interval = 6 * 60 * 60
        scheduler.tolerance = 2 * 60 * 60
        // Apple's default and documented recommendation for deferrable work.
        scheduler.qualityOfService = .background

        scheduler.schedule { completion in
            Task { @MainActor in
                guard Self.conditionsAllowScanning() else {
                    // Reschedule rather than consuming this slot.
                    completion(.deferred)
                    return
                }
                await model.scan()
                completion(.finished)
            }
        }
        self.scheduler = scheduler
    }

    private static func conditionsAllowScanning() -> Bool {
        let info = ProcessInfo.processInfo
        if info.isLowPowerModeEnabled { return false }
        switch info.thermalState {
        case .nominal, .fair: return true
        case .serious, .critical: return false
        @unknown default: return false
        }
    }

    private func presentFatal(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Nie można uruchomić aplikacji"
        alert.informativeText =
            "Katalog reguł jest niespójny, więc aplikacja się nie uruchomi — "
            + "bezpieczniej nie działać wcale niż działać z wadliwą regułą.\n\n\(error)"
        alert.alertStyle = .critical
        alert.runModal()
        NSApp.terminate(nil)
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
