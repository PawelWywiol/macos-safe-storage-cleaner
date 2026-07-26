import SafeStorageCore
import SwiftUI

struct FindingRow: View {
    let finding: Finding
    let isSelected: Bool
    let toggle: () -> Void

    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 10) {
                checkbox

                VStack(alignment: .leading, spacing: 2) {
                    Text(finding.rule.title)
                        .font(.callout)
                        .foregroundStyle(finding.isActionable ? .primary : .secondary)

                    if let reason = finding.blockedReason {
                        Label(reason, systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if finding.rule.tier == .protected {
                        Label("Chronione — tylko informacja", systemImage: "lock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if finding.rule.tier == .caveat {
                        Label(finding.rule.reclaims, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 8)

                Text(Format.bytes(finding.reclaimableBytes))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(finding.isActionable ? .primary : .secondary)
            }

            if isExpanded {
                details
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .contentShape(.rect)
        .onTapGesture { isExpanded.toggle() }
    }

    @ViewBuilder
    private var checkbox: some View {
        if finding.rule.isReportOnly {
            Image(systemName: "lock")
                .foregroundStyle(.tertiary)
                .frame(width: 16)
        } else {
            Toggle("", isOn: .init(get: { isSelected }, set: { _ in toggle() }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!finding.isActionable)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(finding.rule.reclaims)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(finding.paths.prefix(4), id: \.self) { path in
                Text(abbreviate(path))
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if finding.paths.count > 4 {
                Text("+ \(finding.paths.count - 4) więcej")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            if finding.measurement.containsMultiLinkedFiles {
                Text("Zawiera pliki z wieloma dowiązaniami — realny zysk może być mniejszy.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let url = URL(string: finding.rule.source) {
                Link("Źródło", destination: url)
                    .font(.caption)
            }
        }
        .padding(.leading, 26)
        .padding(.top, 2)
    }

    private func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

struct CleanupReportView: View {
    let report: CleanupReport
    let undo: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Honest about the two-step nature of the Trash: nothing is freed until it is
            // emptied, and the app never empties it — that would delete unrelated files.
            Text("Przeniesiono do Kosza: \(Format.bytes(report.expectedBytes))")
                .font(.callout.weight(.medium))
            Text("Miejsce zwolni się po opróżnieniu Kosza.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !report.failures.isEmpty {
                Text("Nie udało się: \(report.failures.count)")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if !report.refusals.isEmpty {
                Text("Pominięto przez zabezpieczenia: \(report.refusals.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button("Otwórz Kosz") {
                    NSWorkspace.shared.open(
                        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash"))
                }
                if !report.undoMap.isEmpty {
                    Button("Cofnij", action: undo)
                }
                Spacer()
                Button("OK", action: dismiss)
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: .rect(cornerRadius: 8))
    }
}
