import AppKit
import ServiceManagement

/// Start-at-login, through `SMAppService.mainApp` — the supported replacement for
/// `SMLoginItemSetEnabled` and for hand-written plists in `~/Library/LaunchAgents`.
///
/// The registration is a system record, not a file this app owns: the user can revoke it in
/// System Settings at any time, which is why the toggle reads `status` back from the system
/// instead of remembering what it last wrote.
enum LaunchAtLogin {

    static var status: SMAppService.Status { SMAppService.mainApp.status }

    static var isEnabled: Bool { status == .enabled }

    /// macOS records the login item against the bundle's path at the moment of registration.
    /// A bundle sitting in a build directory is deleted by the next build, and the login item
    /// then silently points at nothing — the exact failure this toggle is meant to fix.
    static var isInstalled: Bool {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let userApplications = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications").path
        return path.hasPrefix("/Applications/") || path.hasPrefix(userApplications + "/")
    }

    static var location: String { Bundle.main.bundleURL.path }

    /// Registering an already-registered service throws, as does unregistering one that was
    /// never registered, so the current state decides whether there is anything to do.
    static func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        switch (enabled, service.status) {
        case (true, .enabled), (false, .notRegistered):
            return
        case (true, _):
            try service.register()
        case (false, _):
            try service.unregister()
        }
    }

    static func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
