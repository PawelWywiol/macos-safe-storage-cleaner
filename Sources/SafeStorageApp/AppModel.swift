import AppKit
import Foundation
import Observation
import SafeStorageCore

/// Everything the panel displays and everything the user can do to it.
///
/// Main-actor isolated: the views read it directly, and the only work that leaves the main
/// actor is the scan itself, which returns a value rather than mutating shared state.
@MainActor
@Observable
final class AppModel {

    enum Phase: Equatable {
        case idle
        case scanning
        case cleaning
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var result: ScanResult?
    private(set) var lastReport: CleanupReport?
    private(set) var lastScanDate: Date?
    /// Re-checked on every scan: the user may grant the permission while the app is running,
    /// and macOS gives no notification when they do.
    private(set) var hasFullDiskAccess = FullDiskAccess.isGranted

    /// Rule identifiers the user has ticked.
    var selection: Set<String> = []
    /// Whether the caveat tier is visible. Off by default — those rules cost something.
    var showsCaveats = false

    private let catalog: RuleCatalog
    private let denylist: Denylist
    private let firmlinks: FirmlinkBoundaries

    init() throws {
        catalog = try RuleCatalog.bundled()
        denylist = try Denylist.bundled()
        firmlinks = .system()

        // A catalog defect is a programming error, not a runtime condition. Refusing to
        // start is the correct response: the alternative is running with a rule that could
        // delete something protected.
        let defects = catalog.defects(against: denylist)
        guard defects.isEmpty else {
            throw CatalogDefectError(descriptions: defects.map(\.description))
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

    // MARK: - Actions

    func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(FullDiskAccess.settingsURL)
    }

    func scan() async {
        guard phase != .scanning else { return }
        phase = .scanning
        hasFullDiskAccess = FullDiskAccess.isGranted

        let scanner = Scanner(catalog: catalog, denylist: denylist, firmlinks: firmlinks)
        let outcome = await scanner.scan()

        result = outcome
        lastScanDate = Date()
        phase = .idle
        selectDefaults()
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
        let targets = selectedFindings
        guard !targets.isEmpty, phase == .idle else { return }
        phase = .cleaning

        let executor = CleanupExecutor(denylist: denylist, firmlinks: firmlinks)
        let report = executor.execute(targets)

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
}

enum Format {
    static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: value)
    }
}
