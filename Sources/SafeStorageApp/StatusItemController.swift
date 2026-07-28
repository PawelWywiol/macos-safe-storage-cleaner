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

    private let model: AppModel
    private let statusItem: NSStatusItem
    private var panel: NSPanel?
    private var observation: NSObjectProtocol?

    init(model: AppModel) {
        self.model = model
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        configureButton()
        observeModel()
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

        panel.layoutIfNeeded()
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

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 680),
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

        let hosting = NSHostingView(rootView: PanelView(model: model))
        hosting.sizingOptions = [.preferredContentSize]
        panel.contentView = hosting
        return panel
    }

    func dismissPanel() {
        panel?.orderOut(nil)
    }
}
