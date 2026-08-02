import SafeStorageCore
import SwiftUI

/// What is being cleaned, what is waiting, and what already happened — while the rest of the app
/// stays usable. A cleanup can take minutes; this is where those minutes are visible.
struct QueueTabView: View {
    let model: AppModel

    private var queue: CleanupQueue { model.queue }

    var body: some View {
        VStack(spacing: 0) {
            content
            Divider()
            actions
        }
    }

    @ViewBuilder
    private var content: some View {
        if queue.items.isEmpty {
            VStack(spacing: 8) {
                Label("Kolejka jest pusta", systemImage: "tray")
                    .foregroundStyle(.secondary)
                Text("Czyszczenie z zakładki Profile lub Reguły trafia tutaj.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: PanelMetrics.listMinHeight)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(queue.items) { item in
                        row(item)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(minHeight: PanelMetrics.listMinHeight, maxHeight: PanelMetrics.listMaxHeight)
        }
    }

    private func row(_ item: CleanupQueue.Item) -> some View {
        HStack(alignment: .top, spacing: 10) {
            icon(for: item.state)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.callout)
                Text(detail(of: item))
                    .font(.caption)
                    .foregroundStyle(color(for: item.state))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 8)

            Text(Format.bytes(item.expectedBytes))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            // Only waiting items can go. The running one is mid-conversation with a package
            // manager, and there is no safe point to cut that off from here.
            if item.isWaiting {
                Button {
                    queue.remove(item.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.tertiary)
                .help("Usuń z kolejki")
            }
        }
        .padding(8)
        .background(
            .quaternary.opacity(item.state == .running ? 0.5 : 0.25), in: .rect(cornerRadius: 8))
    }

    @ViewBuilder
    private func icon(for state: CleanupQueue.Item.State) -> some View {
        switch state {
        case .waiting:
            Image(systemName: "clock").foregroundStyle(.tertiary)
        case .running:
            ProgressView().controlSize(.small)
        case .done(let result):
            switch result {
            case .trashed, .commandSucceeded, .wouldHaveActed:
                Image(systemName: "checkmark.circle").foregroundStyle(.green)
            case .refused:
                Image(systemName: "minus.circle").foregroundStyle(.secondary)
            case .failed:
                Image(systemName: "xmark.circle").foregroundStyle(.red)
            }
        }
    }

    private func detail(of item: CleanupQueue.Item) -> String {
        switch item.state {
        case .waiting: item.method
        case .running: item.method
        case .done(let result):
            switch result {
            case .trashed(let moved):
                "przeniesiono do Kosza: "
                    + Format.count(moved.count, "pozycja", "pozycje", "pozycji")
            case .commandSucceeded: "gotowe"
            case .refused(let reason): "pominięto — \(reason)"
            case .failed(let reason): reason
            case .wouldHaveActed(let description): description
            }
        }
    }

    private func color(for state: CleanupQueue.Item.State) -> Color {
        guard case .done(let result) = state else { return .secondary }
        switch result {
        case .failed: return .red
        case .refused: return .orange
        default: return .secondary
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if queue.isPaused {
                Button("Wznów", systemImage: "play.fill") { queue.resume() }
            } else {
                Button("Zatrzymaj", systemImage: "pause.fill") { queue.pause() }
                    .disabled(!queue.isBusy)
            }

            if queue.waitingCount > 0 {
                Button("Usuń oczekujące") { queue.removeAllWaiting() }
            }

            Spacer()

            Button("Wyczyść listę") { queue.clearFinished() }
                .disabled(queue.items.allSatisfy { $0.state == .waiting || $0.state == .running })
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(12)
        .overlay(alignment: .bottom) {
            // Said out loud rather than discovered: pressing pause while something is running
            // does not kill it, and a user watching a five-minute prune deserves to know that.
            if queue.isPaused && queue.isRunning {
                Text("Zatrzyma się po bieżącej pozycji")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
