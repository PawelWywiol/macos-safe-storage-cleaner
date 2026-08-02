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
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.callout)
                    if item.permanent {
                        Text("bez Kosza")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.orange.opacity(0.25), in: .capsule)
                    }
                }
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

            menu(for: item)
        }
        .padding(8)
        .background(
            .quaternary.opacity(item.isActive ? 0.5 : 0.25), in: .rect(cornerRadius: 8))
    }

    private func menu(for item: CleanupQueue.Item) -> some View {
        Menu {
            switch item.state {
            case .waiting, .running:
                Button("Zatrzymaj", systemImage: "pause") { queue.hold(item.id) }
            case .held:
                Button("Wznów", systemImage: "play") { queue.requeue(item.id) }
            case .done:
                Button("Ponów", systemImage: "arrow.clockwise") { queue.requeue(item.id) }
            case .stopping:
                EmptyView()
            }

            if item.isPending {
                Divider()
                Button("Przenieś wyżej", systemImage: "arrow.up") { queue.move(item.id, up: true) }
                    .disabled(!queue.canMove(item.id, up: true))
                Button("Przenieś niżej", systemImage: "arrow.down") {
                    queue.move(item.id, up: false)
                }
                .disabled(!queue.canMove(item.id, up: false))
            }

            Divider()
            Button("Usuń z kolejki", systemImage: "xmark", role: .destructive) {
                queue.remove(item.id)
            }
            .disabled(item.state == .stopping)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Opcje pozycji")
    }

    @ViewBuilder
    private func icon(for state: CleanupQueue.Item.State) -> some View {
        switch state {
        case .waiting:
            Image(systemName: "clock").foregroundStyle(.tertiary)
        case .held:
            Image(systemName: "pause.circle").foregroundStyle(.orange)
        case .running, .stopping:
            ProgressView().controlSize(.small)
        case .done(let result):
            switch result {
            case .trashed, .commandSucceeded, .wouldHaveActed:
                Image(systemName: "checkmark.circle").foregroundStyle(.green)
            case .deleted:
                Image(systemName: "trash.slash").foregroundStyle(.green)
            case .refused:
                Image(systemName: "minus.circle").foregroundStyle(.secondary)
            case .failed:
                Image(systemName: "xmark.circle").foregroundStyle(.red)
            }
        }
    }

    private func detail(of item: CleanupQueue.Item) -> String {
        switch item.state {
        case .waiting, .running: item.method
        case .held: "wstrzymane — \(item.method)"
        case .stopping: "zatrzymywanie…"
        case .done(let result):
            switch result {
            case .trashed(let moved):
                "przeniesiono do Kosza: "
                    + Format.count(moved.count, "pozycja", "pozycje", "pozycji")
            case .deleted(let items):
                "usunięto trwale: "
                    + Format.count(items.count, "pozycja", "pozycje", "pozycji")
            case .commandSucceeded: "gotowe"
            case .refused(let reason): "pominięto — \(reason)"
            case .failed(let reason): reason
            case .wouldHaveActed(let description): description
            }
        }
    }

    private func color(for state: CleanupQueue.Item.State) -> Color {
        switch state {
        case .held, .stopping: return .orange
        case .waiting, .running: return .secondary
        case .done(let result):
            switch result {
            case .failed: return .red
            case .refused: return .orange
            default: return .secondary
            }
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

            if queue.waitingCount + queue.heldCount > 0 {
                Button("Usuń oczekujące") { queue.removeAllWaiting() }
            }

            Spacer()

            Button("Wyczyść listę") { queue.clearFinished() }
                .disabled(!queue.items.contains(where: \.isFinished))
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(12)
        .overlay(alignment: .bottom) {
            // Said out loud rather than discovered: this button waits for the current item,
            // whereas stopping that one item from its own menu interrupts the tool.
            if queue.isPaused && queue.isRunning {
                Text("Zatrzyma się po bieżącej pozycji")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
