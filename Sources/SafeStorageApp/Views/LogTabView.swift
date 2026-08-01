import AppKit
import SafeStorageCore
import SwiftUI

/// The record of what the app actually did. Newest first, because the reason a cleanup just
/// failed is the only thing anybody opens this tab for.
struct LogTabView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            content
            Divider()
            actions
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.log.entries.isEmpty {
            VStack(spacing: 8) {
                Label("Dziennik jest pusty", systemImage: "text.alignleft")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: PanelMetrics.listMinHeight)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(model.log.entries.reversed()) { entry in
                        row(entry)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(minHeight: PanelMetrics.listMinHeight, maxHeight: PanelMetrics.listMaxHeight)
        }
    }

    private func row(_ entry: ActivityLog.Entry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.date, format: .dateTime.day().month().hour().minute().second())
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
            Text(entry.message)
                .font(.caption)
                .foregroundStyle(color(for: entry.level))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func color(for level: ActivityLog.Level) -> Color {
        switch level {
        case .info: .primary
        case .warning: .orange
        case .error: .red
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button("Kopiuj") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.log.plainText, forType: .string)
            }
            Spacer()
            Button("Wyczyść dziennik", role: .destructive) { model.log.clear() }
        }
        .disabled(model.log.entries.isEmpty)
        .padding(12)
    }
}
