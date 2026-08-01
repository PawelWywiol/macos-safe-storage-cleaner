import SafeStorageCore
import SwiftUI

/// The rule catalog: every checkbox, grouped by app. This is the browse-and-clean-once view;
/// anything the user wants to repeat belongs in a profile.
struct RulesTabView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            content
            Divider()
            actions
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.groups.isEmpty {
            VStack(spacing: 8) {
                if model.phase == .scanning {
                    ProgressView("Skanowanie…").controlSize(.small)
                } else {
                    Label("Nie znaleziono nic do odzyskania", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: PanelMetrics.listMinHeight)
        } else {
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
            .frame(
                minHeight: PanelMetrics.listMinHeight, maxHeight: PanelMetrics.listMaxHeight)
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            Toggle("Pokaż pozycje z zastrzeżeniem", isOn: $model.showsCaveats)
                .toggleStyle(.checkbox)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                Task { await model.clean() }
            } label: {
                Text("Przenieś do Kosza (\(Format.bytes(model.selectedBytes)))")
                    .frame(maxWidth: .infinity)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canClean)
        }
        .padding(12)
    }
}
