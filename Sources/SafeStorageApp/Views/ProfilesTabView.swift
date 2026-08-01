import SafeStorageCore
import SwiftUI

/// The landing tab: saved profiles, each with its own size and its own button. No checkboxes —
/// picking what a profile contains is a decision the user makes once, in the editor.
struct ProfilesTabView: View {
    @Bindable var model: AppModel

    /// One sheet, not two. Stacking `.sheet(item:)` twice on the same view is a documented way
    /// to get one of them silently ignored on macOS.
    private enum Sheet: Identifiable {
        case editor(CleanupProfile)
        case confirm(CleanupProfile)

        var id: String {
            switch self {
            case .editor(let profile): "editor-\(profile.id)"
            case .confirm(let profile): "confirm-\(profile.id)"
            }
        }
    }

    @State private var sheet: Sheet?

    var body: some View {
        VStack(spacing: 0) {
            if model.profiles.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.profiles) { profile in
                            ProfileCard(
                                profile: profile,
                                bytes: model.plan(for: profile).reclaimableBytes,
                                problems: model.rootProblems(for: profile),
                                isBusy: model.phase != .idle,
                                clean: { sheet = .confirm(profile) },
                                edit: { sheet = .editor(profile) },
                                delete: { model.delete(profile) }
                            )
                        }
                    }
                    .padding(.vertical, 10)
                }
                .frame(
                    minHeight: PanelMetrics.listMinHeight, maxHeight: PanelMetrics.listMaxHeight)
            }

            Divider()
            Button {
                sheet = .editor(CleanupProfile(name: "Nowy profil"))
            } label: {
                Label("Nowy profil", systemImage: "plus")
                    .frame(maxWidth: .infinity)
            }
            .padding(12)
        }
        .sheet(item: $sheet) { presented in
            switch presented {
            case .editor(let profile):
                ProfileEditorView(model: model, profile: profile) { model.upsert($0) }
            case .confirm(let profile):
                ConfirmCleanupView(
                    model: model,
                    profile: profile,
                    confirm: {
                        sheet = nil
                        Task { await model.clean(profile: profile) }
                    },
                    cancel: { sheet = nil }
                )
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up")
                .font(.largeTitle)
                .foregroundStyle(.tertiary)
            Text("Brak profili")
                .font(.headline)
            Text(
                "Profil to zapisany zestaw: wybrane reguły z zakładki „Reguły” plus foldery "
                    + "z projektami, z których można usunąć wyniki builda."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, minHeight: PanelMetrics.listMinHeight)
    }
}

private struct ProfileCard: View {
    let profile: CleanupProfile
    let bytes: Int64
    let problems: [(root: String, reason: String)]
    let isBusy: Bool
    let clean: () -> Void
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(profile.name)
                    .font(.headline)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(problems, id: \.root) { problem in
                    Label(
                        "\(abbreviate(problem.root)): \(problem.reason)",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 6) {
                Text(bytes > 0 ? "do \(Format.bytes(bytes))" : "nic do usunięcia")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(bytes > 0 ? .primary : .secondary)
                Button("Wyczyść", action: clean)
                    .disabled(isBusy || bytes <= 0)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
        .padding(.horizontal, 6)
        .contextMenu {
            Button("Edytuj…", action: edit)
            Button("Usuń profil", role: .destructive, action: delete)
        }
        .onTapGesture(count: 2, perform: edit)
    }

    private var summary: String {
        var parts: [String] = []
        if !profile.ruleIDs.isEmpty {
            parts.append(Format.count(profile.ruleIDs.count, "reguła", "reguły", "reguł"))
        }
        if !profile.projectRoots.isEmpty && !profile.sweepIDs.isEmpty {
            parts.append(
                Format.count(profile.projectRoots.count, "folder", "foldery", "folderów") + " × "
                    + Format.count(profile.sweepIDs.count, "rodzaj", "rodzaje", "rodzajów"))
        }
        return parts.isEmpty
            ? "Pusty — kliknij dwukrotnie, żeby edytować" : parts.joined(separator: " · ")
    }

    private func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

/// Nothing is trashed until the exact list has been shown. For catalog rules the paths are
/// fixed and citable; for a project sweep they were discovered on this machine minutes ago,
/// which is precisely when a preview is worth the extra click.
private struct ConfirmCleanupView: View {
    let model: AppModel
    let profile: CleanupProfile
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        let plan = model.plan(for: profile)

        return VStack(alignment: .leading, spacing: 12) {
            Text("„\(profile.name)” — do Kosza trafi do \(Format.bytes(plan.reclaimableBytes))")
                .font(.headline)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(plan.findings) { finding in
                        row(finding.rule.title, bytes: finding.reclaimableBytes)
                    }
                    ForEach(plan.sweeps, id: \.candidate.id) { instruction in
                        row(
                            "\(instruction.candidate.projectName) / \(instruction.target.label)",
                            bytes: instruction.candidate.reclaimableBytes)
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(height: 280)
            .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 8))

            Text(
                "Wszystko idzie do Kosza, nie kasuje się trwale. Kosz zostaje nietknięty — "
                    + "miejsce zwolni się dopiero po jego opróżnieniu."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Anuluj", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Przenieś do Kosza", action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 460)
    }

    private func row(_ title: String, bytes: Int64) -> some View {
        HStack {
            Text(title)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(Format.bytes(bytes))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
    }
}
