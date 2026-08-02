import SafeStorageCore
import SwiftUI

struct PanelView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            // Two views rather than one long list: the rule catalog is ~70 rows, and putting it
            // in front of someone who only wants to press "clean" on a saved profile buries the
            // one control they came for.
            //
            // A segmented Picker rather than a TabView: on macOS 26 a TabView hoists its bar
            // into the window's title bar, which put the tabs *above* this header and silently
            // ate the height the action button needed.
            Picker("", selection: $model.tab) {
                Text("Profile").tag(AppModel.Tab.profiles)
                Text("Reguły").tag(AppModel.Tab.rules)
                Text("Kolejka").tag(AppModel.Tab.queue)
                Text("Dziennik").tag(AppModel.Tab.log)
                Text("Ustawienia").tag(AppModel.Tab.settings)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            Group {
                switch model.tab {
                case .profiles: ProfilesTabView(model: model)
                case .rules: RulesTabView(model: model)
                case .queue: QueueTabView(model: model)
                case .log: LogTabView(model: model)
                case .settings: SettingsTabView(model: model)
                }
            }

            if model.lastReport != nil || model.queue.isBusy {
                Divider()
                footer
            }
        }
        .frame(width: 500)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Miejsce na dysku")
                    .font(.headline)
                Spacer()
                if model.phase == .scanning {
                    ProgressView().controlSize(.small)
                }
                Button {
                    Task { await model.scan() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(model.phase == .scanning)
                .help("Skanuj ponownie")

                Button("Zakończ") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }

            if let volume = model.volume {
                DiskSummaryView(
                    volume: volume, reclaimable: model.result?.safeReclaimableBytes ?? 0)
            }

            if !model.hasFullDiskAccess {
                permissionNotice
            }
            if case .failed(let message) = model.phase {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
        .padding(16)
    }

    /// Without Full Disk Access several roots read as empty rather than failing, so the app
    /// would under-report instead of erroring. Say so rather than showing a quietly wrong total.
    private var permissionNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Brak pełnego dostępu do dysku", systemImage: "lock.shield")
                .font(.callout.weight(.medium))
            Text(
                "Bez tego uprawnienia część katalogów jest niewidoczna i wynik jest zaniżony. "
                    + "Aplikacja nie wysyła niczego do sieci — możesz to sprawdzić komendą "
                    + "codesign -d --entitlements -"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Button("Otwórz Ustawienia systemowe") { model.openFullDiskAccessSettings() }
                .buttonStyle(.borderless)
                .font(.callout)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: .rect(cornerRadius: 8))
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        VStack(spacing: 10) {
            if model.queue.isBusy {
                // A live line rather than a spinner: the queue can take minutes, and "still
                // working" without a number reads as "stuck".
                Button {
                    model.tab = .queue
                } label: {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(
                            "W kolejce: "
                                + Format.count(
                                    model.queue.waitingCount + (model.queue.isRunning ? 1 : 0),
                                    "pozycja", "pozycje", "pozycji")
                                + " · do \(Format.bytes(model.queue.remainingBytes))"
                        )
                        .font(.callout)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
            if let report = model.lastReport {
                CleanupReportView(
                    report: report,
                    undo: model.undoLastCleanup,
                    dismiss: model.dismissReport,
                    showLog: { model.tab = .log }
                )
            }
        }
        .padding(16)
    }
}

/// The scrolling region of each tab is bounded so the panel has a finite natural height that
/// the window can be sized to. Without an upper bound a 70-rule catalog would ask for a window
/// taller than the display; without a lower bound the panel would collapse when a tab is empty.
enum PanelMetrics {
    static let listMinHeight: CGFloat = 220
    static let listMaxHeight: CGFloat = 380
}

/// Shared by both tabs so a group of rows looks the same wherever it appears.
struct GroupHeader: View {
    let app: String
    let bytes: Int64

    var body: some View {
        HStack {
            Text(app)
                .font(.subheadline.weight(.semibold))
            Spacer()
            Text(Format.bytes(bytes))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 4)
    }
}
