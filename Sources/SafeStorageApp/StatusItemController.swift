import AppKit
import Observation
import SwiftUI

/// The menu bar shell: an `NSStatusItem` plus a floating panel hosting the SwiftUI views.
///
/// AppKit rather than SwiftUI's `MenuBarExtra` because this app needs three things
/// `MenuBarExtra` does not provide: live text in the status item itself, a button inside the
/// panel that can dismiss it, and survival when the user drags the icon out of the menu bar
/// (a menu-bar-only SwiftUI app is terminated in that case, which would kill a background
/// scanner mid-run).
@MainActor
final class StatusItemController {

    private static let preferredHeight: CGFloat = 640

    private let model: AppModel
    private let statusItem: NSStatusItem
    private var panel: NSPanel?
    private var observation: NSObjectProtocol?

    init(model: AppModel) {
        self.model = model
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        configureButton()
        observeModel()
        observeLayout()
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }
        button.image = NSImage(
            systemSymbolName: "internaldrive", accessibilityDescription: "Miejsce na dysku")
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(togglePanel)
    }

    /// Re-renders the status title whenever the model changes. `withObservationTracking`
    /// fires once per change, so it re-arms itself each time.
    private func observeModel() {
        withObservationTracking {
            _ = model.statusTitle
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refreshTitle()
                self?.observeModel()
            }
        }
        refreshTitle()
    }

    /// Keeps the open panel the right height. The two tabs differ in size and the header grows
    /// by the permission notice, so a panel sized once at open would clip the tab the user
    /// switched to. The top edge stays anchored under the menu bar; the bottom moves.
    private func observeLayout() {
        withObservationTracking {
            _ = model.tab
            _ = model.phase
            _ = model.lastReport
            _ = model.hasFullDiskAccess
            _ = model.showsCaveats
            _ = model.profiles
            _ = model.launchAtLogin
            _ = model.launchAtLoginError
            _ = model.log.entries
            _ = model.queue.items
            _ = model.queue.isPaused
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if let panel = self.panel, panel.isVisible {
                    let top = panel.frame.maxY
                    self.resize(panel, on: panel.screen)
                    panel.setFrameOrigin(
                        NSPoint(x: panel.frame.minX, y: top - panel.frame.height))
                }
                self.observeLayout()
            }
        }
    }

    private func refreshTitle() {
        statusItem.button?.title = model.statusTitle.map { " \($0)" } ?? ""
    }

    // MARK: - Panel

    @objc private func togglePanel() {
        if let panel, panel.isVisible {
            panel.orderOut(nil)
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        let panel = panel ?? makePanel()
        self.panel = panel

        guard let button = statusItem.button, let buttonWindow = button.window else { return }
        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))

        resize(panel, on: buttonWindow.screen)
        let size = panel.frame.size
        let origin = NSPoint(
            x: min(
                buttonFrame.midX - size.width / 2,
                (buttonWindow.screen?.visibleFrame.maxX ?? buttonFrame.maxX) - size.width - 8),
            y: buttonFrame.minY - size.height - 6
        )
        panel.setFrameOrigin(origin)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Sizes the panel to whatever its content currently needs, capped by the display.
    ///
    /// Measured explicitly rather than left to `preferredContentSize`: on this macOS the
    /// window either ignored the propagated size or collapsed to zero. `fittingSize` on the
    /// hosting controller's view is the one number that proved reliable.
    private func resize(_ panel: NSPanel, on screen: NSScreen?) {
        guard let content = panel.contentViewController?.view else { return }
        content.layoutSubtreeIfNeeded()

        // `fittingSize` is the layout's *minimum*, not its ideal, so using it directly would
        // pin the panel to its floor and leave the list cramped. Aim for a comfortable height,
        // never below the minimum (that is what clipped the button) and never past the screen.
        let minimum = content.fittingSize
        let available = ((screen ?? NSScreen.main)?.visibleFrame.height ?? 900) - 24
        let height = min(max(minimum.height, Self.preferredHeight), available)
        panel.setContentSize(NSSize(width: minimum.width, height: height))
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 600),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel, .closable],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = false
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = true
        panel.animationBehavior = .utilityWindow
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        // A hosting *controller* rather than a hosting view: only the controller propagates
        // SwiftUI's ideal size to the window as `preferredContentSize`, which is what lets the
        // panel grow and shrink with its content instead of clipping it.
        panel.contentViewController = NSHostingController(rootView: PanelView(model: model))
        return panel
    }

    func dismissPanel() {
        panel?.orderOut(nil)
    }
}
