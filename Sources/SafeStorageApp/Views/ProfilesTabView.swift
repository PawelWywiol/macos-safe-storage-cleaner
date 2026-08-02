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
                                problems: model.problems(for: profile),
                                isBusy: model.phase == .scanning,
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
                    confirm: { permanently in
                        sheet = nil
                        model.clean(profile: profile, permanently: permanently)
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
    let problems: [String]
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
                ForEach(problems, id: \.self) { problem in
                    Label(problem, systemImage: "exclamationmark.triangle")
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
                HStack(spacing: 4) {
                    Button("Wyczyść", action: clean)
                        .disabled(isBusy || bytes <= 0)
                    // A visible button rather than only a right-click: a menu nobody can see is
                    // a menu nobody finds.
                    Menu {
                        Button("Edytuj…", action: edit)
                        Button("Usuń profil", role: .destructive, action: delete)
                    } label: {
                        VerticalEllipsis()
                    }
                    // `.button`, not `.borderlessButton`: the borderless style hands the label to
                    // AppKit, which keeps the symbol and throws the geometry away — a rotated
                    // `ellipsis` came out horizontal. This style renders the label in SwiftUI.
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Więcej opcji")
                }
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

}

/// Three dots stacked, drawn rather than named: `ellipsis.vertical` does not exist in this
/// system's symbol set, and rotating `ellipsis` only works where SwiftUI draws the label itself.
private struct VerticalEllipsis: View {
    var body: some View {
        VStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { _ in
                Circle().frame(width: 4, height: 4)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .contentShape(.rect)
    }
}

/// Nothing is trashed until the exact list has been shown. For catalog rules the paths are
/// fixed and citable; for a project sweep they were discovered on this machine minutes ago,
/// which is precisely when a preview is worth the extra click.
private struct ConfirmCleanupView: View {
    let model: AppModel
    let profile: CleanupProfile
    let confirm: (Bool) -> Void
    let cancel: () -> Void

    /// Off every single time this sheet opens. Nothing persists it, by design: an irreversible
    /// default is one forgotten checkbox away from losing work the user meant to keep.
    @State private var permanently = false

    var body: some View {
        let plan = model.plan(for: profile)

        return VStack(alignment: .leading, spacing: 12) {
            Text(
                permanently
                    ? "„\(profile.name)” — trwale zniknie do \(Format.bytes(plan.reclaimableBytes))"
                    : "„\(profile.name)” — do Kosza trafi do \(Format.bytes(plan.reclaimableBytes))"
            )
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

            Toggle("Usuń od razu, z pominięciem Kosza", isOn: $permanently)
                .toggleStyle(.checkbox)
                .font(.callout)

            Text(explanation)
                .font(.caption)
                .foregroundStyle(permanently ? .orange : .secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Anuluj", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(permanently ? "Usuń trwale" : "Przenieś do Kosza") { confirm(permanently) }
                    // No Enter shortcut on the irreversible version: the destructive button must
                    // be aimed at, not fallen onto.
                    .keyboardShortcut(permanently ? nil : .defaultAction)
                    .disabled(plan.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 460)
    }

    private var explanation: String {
        permanently
            ? "Pliki znikną od razu. Nie trafią do Kosza i nie da się ich przywrócić — ani tą "
                + "aplikacją, ani przez „Przywróć” w Finderze. Reguły uruchamiane własnym "
                + "poleceniem narzędzia (docker, pnpm, uv…) i tak sprzątają po swojemu, na nie "
                + "ta opcja nie wpływa."
            : "Wszystko idzie do Kosza, nie kasuje się trwale. Kosz zostaje nietknięty — "
                + "miejsce zwolni się dopiero po jego opróżnieniu."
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
