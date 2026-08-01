import AppKit
import Foundation
import Observation
import SafeStorageCore

/// Everything the panel displays and everything the user can do to it.
///
/// Main-actor isolated: the views read it directly, and the only work that leaves the main
/// actor is scanning, which returns a value rather than mutating shared state.
@MainActor
@Observable
final class AppModel {

    enum Phase: Equatable {
        case idle
        case scanning
        case cleaning
        case failed(String)
    }

    enum Tab: Hashable {
        case profiles
        case rules
        case log
        case settings
    }

    private(set) var phase: Phase = .idle
    private(set) var result: ScanResult?
    /// Sweep results keyed by project folder, shared by every profile that names that folder.
    private(set) var sweeps: [String: SweepResult] = [:]
    private(set) var lastReport: CleanupReport?
    private(set) var lastScanDate: Date?
    /// Re-checked on every scan: the user may grant the permission while the app is running,
    /// and macOS gives no notification when they do.
    private(set) var hasFullDiskAccess = FullDiskAccess.isGranted
    /// Read back from the system rather than stored: the user can revoke the login item in
    /// System Settings without the app hearing about it.
    private(set) var launchAtLogin = LaunchAtLogin.status
    private(set) var launchAtLoginError: String?

    var tab: Tab = .profiles
    /// Rule identifiers ticked in the rules tab, for a one-off cleanup.
    var selection: Set<String> = []
    /// Whether the caveat tier is visible. Off by default — those rules cost something.
    var showsCaveats = false

    private(set) var profiles: [CleanupProfile] = []
    /// The profile whose cleanup is waiting for confirmation.
    var pendingProfile: CleanupProfile?

    let sweepCatalog: SweepCatalog
    let log = ActivityLog()

    private let catalog: RuleCatalog
    private let denylist: Denylist
    private let firmlinks: FirmlinkBoundaries
    private let profileStore = ProfileStore()

    init() throws {
        catalog = try RuleCatalog.bundled()
        denylist = try Denylist.bundled()
        sweepCatalog = try SweepCatalog.bundled()
        firmlinks = .system()

        // A catalog defect is a programming error, not a runtime condition. Refusing to
        // start is the correct response: the alternative is running with a rule that could
        // delete something protected.
        let defects =
            catalog.defects(against: denylist).map(\.description)
            + sweepCatalog.defects().map(\.description)
        guard defects.isEmpty else { throw CatalogDefectError(descriptions: defects) }

        profiles = profileStore.load(
            knownRuleIDs: Set(catalog.rules.map(\.id)),
            knownSweepIDs: Set(sweepCatalog.targets.map(\.id)))

        // Seeded only when no file has ever been written. An empty first screen would leave the
        // user to assemble the obvious profile by hand; re-seeding after they deleted it would
        // be the app arguing with them.
        if profiles.isEmpty, !FileManager.default.fileExists(atPath: profileStore.url.path) {
            profiles = [
                CleanupProfile(
                    name: "Bezpieczne czyszczenie",
                    ruleIDs: Set(
                        catalog.rules.filter { $0.tier == .safe && !$0.isReportOnly }.map(\.id)))
            ]
            try? profileStore.save(profiles)
        }
    }

    struct CatalogDefectError: Error, CustomStringConvertible {
        let descriptions: [String]
        var description: String { descriptions.joined(separator: "\n") }
    }

    // MARK: - Presentation

    var statusTitle: String? {
        guard let bytes = result?.safeReclaimableBytes, bytes > 0 else { return nil }
        return Format.bytes(bytes)
    }

    var volume: VolumeStats? { result?.volume }

    /// Groups worth showing: those with something measured, biggest first.
    var groups: [FindingGroup] {
        (result?.groups ?? []).filter { $0.totalMeasuredBytes > 0 }
    }

    var selectedBytes: Int64 {
        selectedFindings.reduce(0) { $0 + $1.reclaimableBytes }
    }

    var selectedFindings: [Finding] {
        (result?.allFindings ?? []).filter { selection.contains($0.id) && $0.isActionable }
    }

    var canClean: Bool {
        phase == .idle && !selectedFindings.isEmpty
    }

    func isVisible(_ finding: Finding) -> Bool {
        switch finding.rule.tier {
        case .safe, .protected: true
        case .caveat: showsCaveats
        }
    }

    // MARK: - Profiles

    func plan(for profile: CleanupProfile) -> ProfilePlan {
        ProfilePlanner.plan(
            for: profile, findings: result?.allFindings ?? [], sweeps: sweeps,
            catalog: sweepCatalog)
    }

    /// Everything standing between a profile and a working cleanup, in the user's words.
    ///
    /// Without this a profile whose rules are all blocked just reads "nic do usunięcia", which
    /// is true and useless: the user cannot tell a profile that has nothing left to clean from
    /// one waiting on a daemon they only have to start.
    func problems(for profile: CleanupProfile) -> [String] {
        let folders = profile.projectRoots.compactMap { root -> String? in
            guard let rejection = sweeps[root]?.rejection else { return nil }
            return "\(Self.abbreviate(root)): \(rejection)"
        }
        let blocked =
            (result?.allFindings ?? [])
            .filter {
                profile.ruleIDs.contains($0.id) && !$0.isActionable && $0.reclaimableBytes > 0
            }
            .compactMap(\.blockedReason)
        // Two Docker rules blocked by the same stopped daemon are one problem, not two.
        return folders + Set(blocked).sorted()
    }

    static func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    func upsert(_ profile: CleanupProfile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        persistProfiles()
        Task { await scan() }
    }

    func delete(_ profile: CleanupProfile) {
        profiles.removeAll { $0.id == profile.id }
        persistProfiles()
    }

    private func persistProfiles() {
        do {
            try profileStore.save(profiles)
        } catch {
            phase = .failed("Nie udało się zapisać profili: \(error.localizedDescription)")
            log.error("Nie udało się zapisać profili: \(error.localizedDescription)")
        }
    }

    // MARK: - Actions

    func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(FullDiskAccess.settingsURL)
    }

    // MARK: - Settings

    func refreshLaunchAtLogin() {
        launchAtLogin = LaunchAtLogin.status
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLogin.setEnabled(enabled)
            launchAtLoginError = nil
            log.info("Autostart \(enabled ? "włączony" : "wyłączony") — \(LaunchAtLogin.location)")
        } catch {
            launchAtLoginError = error.localizedDescription
            log.error("Autostart — nie udało się zmienić: \(error.localizedDescription)")
        }
        // The system is the source of truth even when the call succeeded: it may have parked
        // the request on the user's approval instead of enabling it.
        refreshLaunchAtLogin()
    }

    func openLoginItemsSettings() {
        LaunchAtLogin.openSettings()
    }

    func scan() async {
        guard phase != .scanning else { return }
        phase = .scanning
        hasFullDiskAccess = FullDiskAccess.isGranted

        let scanner = Scanner(catalog: catalog, denylist: denylist, firmlinks: firmlinks)
        let sweepWork = ProfilePlanner.sweepWork(for: profiles)
        let sweeper = ProjectSweeper(
            catalog: sweepCatalog, denylist: denylist, firmlinks: firmlinks)

        // The two walks are independent and the project sweep is by far the slower of the two,
        // so they run together rather than one after the other.
        async let rules = scanner.scan()
        async let projects = Self.runSweeps(sweeper, plan: sweepWork)

        result = await rules
        sweeps = await projects
        lastScanDate = Date()
        phase = .idle
        selectDefaults()

        log.info(
            "Skan zakończony: \(Format.count(groups.count, "aplikacja", "aplikacje", "aplikacji")), "
                + "do odzyskania "
                + "\(Format.bytes(result?.safeReclaimableBytes ?? 0))"
                + (hasFullDiskAccess ? "" : " (bez pełnego dostępu do dysku — wynik zaniżony)"))
        for (root, problem) in sweeps.compactMap({ key, value in
            value.rejection.map { (key, "\($0)") }
        }) {
            log.warning("Folder projektu pominięty — \(root): \(problem)")
        }
    }

    private static func runSweeps(
        _ sweeper: ProjectSweeper, plan: [String: Set<String>]
    ) async -> [String: SweepResult] {
        guard !plan.isEmpty else { return [:] }
        return await Task.detached(priority: .utility) {
            var results: [String: SweepResult] = [:]
            for (root, targetIDs) in plan {
                results[root] = sweeper.sweep(root: root, targetIDs: targetIDs)
            }
            return results
        }.value
    }

    /// Ticks everything in the safe tier that can actually be acted on. Caveats stay off:
    /// they cost a re-download or a rebuild, so they are the user's explicit choice.
    private func selectDefaults() {
        guard let result else { return }
        selection = Set(
            result.findings(in: .safe).filter(\.isActionable).map(\.id))
    }

    func toggle(_ finding: Finding) {
        guard finding.isActionable else { return }
        if selection.contains(finding.id) {
            selection.remove(finding.id)
        } else {
            selection.insert(finding.id)
        }
    }

    func clean() async {
        await run(findings: selectedFindings, sweeps: [], label: "zaznaczone reguły")
    }

    func clean(profile: CleanupProfile) async {
        let plan = plan(for: profile)
        await run(findings: plan.findings, sweeps: plan.sweeps, label: "profil „\(profile.name)”")
    }

    private func run(
        findings: [Finding], sweeps instructions: [SweepInstruction], label: String
    ) async {
        guard !findings.isEmpty || !instructions.isEmpty, phase == .idle else { return }
        phase = .cleaning

        let expected =
            findings.reduce(0) { $0 + $1.reclaimableBytes }
            + instructions.reduce(0) { $0 + $1.candidate.reclaimableBytes }
        log.info(
            "Czyszczenie — \(label): "
                + Format.count(
                    findings.count + instructions.count, "pozycja", "pozycje", "pozycji") + ", "
                + "do \(Format.bytes(expected))")
        // Logged before acting, and from the rule rather than from the outcome, so the record
        // says what was attempted even if the process dies mid-run.
        for finding in findings {
            log.info("  → \(finding.rule.title): \(Self.method(for: finding))")
        }
        for instruction in instructions {
            log.info(
                "  → \(instruction.candidate.projectName) / \(instruction.target.label): "
                    + "do Kosza \(instruction.candidate.path)")
        }

        let executor = CleanupExecutor(denylist: denylist, firmlinks: firmlinks)
        let report = executor.execute(findings, sweeps: instructions)
        record(report)

        lastReport = report
        phase = .idle
        await scan()
    }

    /// How a rule will act, spelled out. A command rule that fails is unreadable without the
    /// command line that produced the failure.
    private static func method(for finding: Finding) -> String {
        switch finding.rule.action.kind {
        case .command:
            let executable = finding.rule.action.resolvedExecutable ?? "(nie znaleziono programu)"
            return ([executable] + (finding.rule.action.args ?? [])).joined(separator: " ")
        case .removeDirectory:
            return "do Kosza: \(finding.paths.joined(separator: ", "))"
        case .removeContents:
            return "do Kosza zawartość: \(finding.paths.joined(separator: ", "))"
        case .reportOnly:
            return "tylko informacyjna"
        }
    }

    private func record(_ report: CleanupReport) {
        for outcome in report.outcomes {
            switch outcome.result {
            case .trashed(let moved):
                log.info(
                    "  ✓ \(outcome.ruleTitle): do Kosza "
                        + Format.count(moved.count, "pozycja", "pozycje", "pozycji") + " "
                        + "(\(Format.bytes(outcome.expectedBytes)))")
            case .commandSucceeded(let output):
                let tail = output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(200)
                log.info(
                    "  ✓ \(outcome.ruleTitle): polecenie zakończone"
                        + (tail.isEmpty ? "" : " — \(tail)"))
            case .refused(let reason):
                log.warning("  ⤫ \(outcome.ruleTitle): pominięto — \(reason)")
            case .failed(let reason):
                log.error("  ✗ \(outcome.ruleTitle): \(reason)")
            case .wouldHaveActed(let description):
                log.info("  · \(outcome.ruleTitle): próba na sucho — \(description)")
            }
        }
        log.info(
            "Zakończono: do Kosza \(Format.bytes(report.trashedBytes)), "
                + "błędów \(report.failures.count), pominiętych \(report.refusals.count)")
    }

    func undoLastCleanup() {
        guard let report = lastReport, !report.undoMap.isEmpty else { return }
        let executor = CleanupExecutor(denylist: denylist, firmlinks: firmlinks)
        let failures = executor.undo(report.undoMap)
        lastReport = nil
        if failures.isEmpty {
            log.info(
                "Cofnięto: przywrócono "
                    + Format.count(report.undoMap.count, "pozycję", "pozycje", "pozycji")
                    + " z Kosza")
        } else {
            // Genitive after a negation is "pozycji" for every count, so no plural rule here.
            phase = .failed("Nie udało się przywrócić \(failures.count) pozycji")
            for (path, reason) in failures {
                log.error("Nie przywrócono \(path): \(reason)")
            }
        }
        Task { await scan() }
    }

    func dismissReport() {
        lastReport = nil
    }

    // MARK: - Editing support

    /// Whether a folder may be added to a profile, and why not when it may not.
    func rejection(forProjectRoot path: String) -> String? {
        ProjectRoot.rejection(for: path, denylist: denylist, firmlinks: firmlinks)
            .map { "\($0)" }
    }

    /// Rules a profile editor can offer: everything actionable in principle, whether or not
    /// this machine currently has anything to clean under it.
    var selectableRules: [Rule] {
        catalog.rules.filter { !$0.isReportOnly }.sorted {
            ($0.app, $0.title) < ($1.app, $1.title)
        }
    }
}
