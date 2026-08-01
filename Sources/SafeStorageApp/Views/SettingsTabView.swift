import ServiceManagement
import SwiftUI

/// Settings. One switch so far, but the one the user has no other way to reach: an agent app
/// has no Dock icon to right-click and no window to hold a menu bar of its own.
struct SettingsTabView: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Uruchamiaj przy logowaniu", isOn: enabled)
                    .toggleStyle(.switch)
                    .font(.callout.weight(.medium))

                Text(
                    "Aplikacja wystartuje w tle po zalogowaniu i sama pojawi się w pasku menu. "
                        + "Skanowanie zaczyna się dopiero po starcie i nie usuwa niczego samo."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                if model.launchAtLogin == .requiresApproval {
                    notice(
                        "macOS czeka na zgodę",
                        detail: "Włącz „Safe Storage Cleaner” w Elementach logowania.",
                        action: ("Otwórz Elementy logowania", model.openLoginItemsSettings))
                }

                if let error = model.launchAtLoginError {
                    notice("Nie udało się zmienić ustawienia", detail: error, action: nil)
                }

                // Registration points macOS at the bundle where it stands now. From a build
                // directory that path disappears with the next build and the login item dies
                // without a word — worth saying before the user trusts the switch.
                if !LaunchAtLogin.isInstalled {
                    notice(
                        "Aplikacja jest poza folderem Programy",
                        detail:
                            "\(LaunchAtLogin.location)\n\nSystem zapamiętuje tę ścieżkę. "
                            + "Przenieś aplikację do /Applications, zanim włączysz autostart — "
                            + "inaczej przestanie działać po przeniesieniu lub przebudowaniu.",
                        action: nil)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: PanelMetrics.listMinHeight, maxHeight: PanelMetrics.listMaxHeight)
        .onAppear { model.refreshLaunchAtLogin() }
    }

    private var enabled: Binding<Bool> {
        Binding(
            get: { model.launchAtLogin == .enabled },
            set: { model.setLaunchAtLogin($0) })
    }

    private func notice(
        _ title: String, detail: String, action: (label: String, run: () -> Void)?
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "exclamationmark.triangle")
                .font(.callout.weight(.medium))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                Button(action.label, action: action.run)
                    .buttonStyle(.borderless)
                    .font(.callout)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: .rect(cornerRadius: 8))
    }
}
