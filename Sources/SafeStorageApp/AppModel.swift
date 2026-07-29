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

    var tab: Tab = .profiles
    /// Rule identifiers ticked in the rules tab, for a one-off cleanup.
    var selection: Set<String> = []
    /// Whether the caveat tier is visible. Off by default — those rules cost something.
    var showsCaveats = false

    private(set) var profiles: [CleanupProfile] = []
    /// The profile whose cleanup is waiting for confirmation.
    var pendingProfile: CleanupProfile?

    let sweepCatalog: SweepCatalog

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

    /// Folders in a profile that cannot be used, with the reason, so a profile never fails
    /// silently after the user moves or renames a directory.
    func rootProblems(for profile: CleanupProfile) -> [(root: String, reason: String)] {
        profile.projectRoots.compactMap { root in
            guard let rejection = sweeps[root]?.rejection else { return nil }
            return (root, "\(rejection)")
        }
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
        }
    }

    // MARK: - Actions

    func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(FullDiskAccess.settingsURL)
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
        await run(findings: selectedFindings, sweeps: [])
    }

    func clean(profile: CleanupProfile) async {
        let plan = plan(for: profile)
        await run(findings: plan.findings, sweeps: plan.sweeps)
    }

    private func run(findings: [Finding], sweeps instructions: [SweepInstruction]) async {
        guard !findings.isEmpty || !instructions.isEmpty, phase == .idle else { return }
        phase = .cleaning

        let executor = CleanupExecutor(denylist: denylist, firmlinks: firmlinks)
        let report = executor.execute(findings, sweeps: instructions)

        lastReport = report
        phase = .idle
        await scan()
    }

    func undoLastCleanup() {
        guard let report = lastReport, !report.undoMap.isEmpty else { return }
        let executor = CleanupExecutor(denylist: denylist, firmlinks: firmlinks)
        let failures = executor.undo(report.undoMap)
        lastReport = nil
        if !failures.isEmpty {
            phase = .failed("Nie udało się przywrócić \(failures.count) pozycji")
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

enum Format {
    static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: value)
    }
}
