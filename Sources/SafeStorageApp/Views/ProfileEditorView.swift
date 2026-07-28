import AppKit
import SafeStorageCore
import SwiftUI

/// Where a profile's contents get decided. Two sections, because they are two different kinds
/// of decision: which catalog rules to include, and which of the user's own project folders to
/// sweep. The second one is the only place in the app where the user widens what it may touch,
/// so every folder is validated as it is added and the reason for a refusal is shown inline.
struct ProfileEditorView: View {
    let model: AppModel
    let save: (CleanupProfile) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: CleanupProfile
    @State private var section: Section = .rules
    @State private var folderError: String?

    private enum Section: Hashable {
        case rules
        case projects
    }

    init(model: AppModel, profile: CleanupProfile, save: @escaping (CleanupProfile) -> Void) {
        self.model = model
        self.save = save
        _draft = State(initialValue: profile)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Nazwa profilu", text: $draft.name)
                .textFieldStyle(.roundedBorder)
                .font(.headline)

            Picker("", selection: $section) {
                Text("Reguły (\(draft.ruleIDs.count))").tag(Section.rules)
                Text("Projekty (\(draft.projectRoots.count))").tag(Section.projects)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch section {
                case .rules: rulesSection
                case .projects: projectsSection
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            HStack {
                Button("Anuluj") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Gotowe") {
                    save(draft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 520, height: 620)
    }

    // MARK: - Rules

    private var rulesSection: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(groupedRules, id: \.app) { group in
                    Text(group.app)
                        .font(.subheadline.weight(.semibold))
                        .padding(.top, 12)
                        .padding(.bottom, 2)

                    ForEach(group.rules) { rule in
                        Toggle(isOn: binding(for: rule.id)) {
                            HStack(spacing: 6) {
                                Text(rule.title).font(.callout)
                                if rule.tier == .caveat {
                                    Image(systemName: "exclamationmark.triangle")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                        .help(rule.reclaims)
                                }
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
        }
        .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 8))
    }

    private var groupedRules: [(app: String, rules: [Rule])] {
        Dictionary(grouping: model.selectableRules, by: \.app)
            .map { (app: $0.key, rules: $0.value) }
            .sorted { $0.app < $1.app }
    }

    private func binding(for ruleID: String) -> Binding<Bool> {
        Binding(
            get: { draft.ruleIDs.contains(ruleID) },
            set: { isOn in
                if isOn {
                    draft.ruleIDs.insert(ruleID)
                } else {
                    draft.ruleIDs.remove(ruleID)
                }
            })
    }

    // MARK: - Projects

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Foldery z projektami")
                .font(.subheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 4) {
                ForEach(draft.projectRoots, id: \.self) { root in
                    HStack {
                        Image(systemName: "folder")
                            .foregroundStyle(.secondary)
                        Text(abbreviate(root))
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            draft.projectRoots.removeAll { $0 == root }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                if draft.projectRoots.isEmpty {
                    Text("Nic nie wybrano — profil będzie działał tylko na regułach.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 8))

            HStack {
                Button("Dodaj folder…", action: addFolder)
                if let folderError {
                    Label(folderError, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }

            Text("Co usuwać w znalezionych projektach")
                .font(.subheadline.weight(.semibold))
                .padding(.top, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.sweepCatalog.targets) { target in
                        sweepRow(target)
                    }
                }
                .padding(8)
            }
            .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 8))

            Stepper(
                value: $draft.minimumProjectAgeInDays, in: 0...90
            ) {
                Text(
                    draft.minimumProjectAgeInDays == 0
                        ? "Nie pomijaj świeżo używanych projektów"
                        : "Pomiń projekty używane w ostatnich \(draft.minimumProjectAgeInDays) dniach"
                )
                .font(.callout)
            }
        }
    }

    private func sweepRow(_ target: SweepTarget) -> some View {
        Toggle(
            isOn: Binding(
                get: { draft.sweepIDs.contains(target.id) },
                set: { isOn in
                    if isOn {
                        draft.sweepIDs.insert(target.id)
                    } else {
                        draft.sweepIDs.remove(target.id)
                    }
                })
        ) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(target.label).font(.callout.monospaced())
                    Text(target.ecosystem).font(.caption).foregroundStyle(.secondary)
                    if target.tier == .caveat {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Text(target.reclaims)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 2)
    }

    private func addFolder() {
        folderError = nil
        guard let url = FolderPicker.chooseDirectory() else { return }
        if let reason = model.rejection(forProjectRoot: url.path) {
            folderError = reason
            return
        }
        let path = url.path
        if !draft.projectRoots.contains(path) {
            draft.projectRoots.append(path)
        }
    }

    private func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

enum FolderPicker {
    /// The panel hides on deactivation, which an open panel would trigger — so that behaviour
    /// is suspended for exactly as long as the picker is up.
    @MainActor
    static func chooseDirectory() -> URL? {
        let panel = NSApp.keyWindow as? NSPanel
        let wasHidingOnDeactivate = panel?.hidesOnDeactivate
        panel?.hidesOnDeactivate = false
        defer { if let wasHidingOnDeactivate { panel?.hidesOnDeactivate = wasHidingOnDeactivate } }

        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.allowsMultipleSelection = false
        open.prompt = "Dodaj"
        open.message = "Wybierz folder, w którym trzymasz projekty"
        open.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        NSApp.activate(ignoringOtherApps: true)
        return open.runModal() == .OK ? open.url : nil
    }
}
