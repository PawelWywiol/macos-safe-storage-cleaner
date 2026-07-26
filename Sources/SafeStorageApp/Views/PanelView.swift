import SafeStorageCore
import SwiftUI

struct PanelView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 420)
        .frame(maxHeight: 620)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Miejsce na dysku")
                    .font(.headline)
                Spacer()
                Button {
                    Task { await model.scan() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(model.phase == .scanning)
                .help("Skanuj ponownie")
            }

            if let volume = model.volume {
                DiskSummaryView(
                    volume: volume, reclaimable: model.result?.safeReclaimableBytes ?? 0)
            }

            if !model.hasFullDiskAccess {
                permissionNotice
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

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .scanning where model.result == nil:
            centered {
                ProgressView("Skanowanie…")
                    .controlSize(.small)
            }

        case .failed(let message):
            centered {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }

        default:
            if model.groups.isEmpty {
                centered {
                    Label("Nie znaleziono nic do odzyskania", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
            } else {
                findingsList
            }
        }
    }

    private var findingsList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(model.groups) { group in
                    let visible = group.findings.filter(model.isVisible)
                    if !visible.isEmpty {
                        GroupHeader(app: group.app, bytes: group.totalMeasuredBytes)
                        ForEach(visible) { finding in
                            FindingRow(
                                finding: finding,
                                isSelected: model.selection.contains(finding.id),
                                toggle: { model.toggle(finding) }
                            )
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func centered<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack { content() }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 10) {
            if let report = model.lastReport {
                CleanupReportView(
                    report: report,
                    undo: model.undoLastCleanup,
                    dismiss: model.dismissReport
                )
            }

            Toggle("Pokaż pozycje z zastrzeżeniem", isOn: $model.showsCaveats)
                .toggleStyle(.checkbox)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack {
                Button("Zakończ") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    Task { await model.clean() }
                } label: {
                    if model.phase == .cleaning {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Przenieś do Kosza (\(Format.bytes(model.selectedBytes)))")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canClean)
            }
        }
        .padding(16)
    }
}

private struct GroupHeader: View {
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
