import Foundation
import SafeStorageCore

/// Headless scan report. Same core, no UI — this is what verifies the catalog on a real
/// machine and what a CI job can assert against.
enum CommandLineReport {

    static func run(dryRun: Bool) async throws {
        let catalog = try RuleCatalog.bundled()
        let denylist = try Denylist.bundled()

        let defects = catalog.defects(against: denylist)
        guard defects.isEmpty else {
            for defect in defects {
                FileHandle.standardError.write(Data("DEFEKT: \(defect)\n".utf8))
            }
            exit(1)
        }

        print(
            "Katalog: \(catalog.rules.count) reguł, \(denylist.entries.count) ścieżek chronionych")
        print("Skanowanie…\n")

        let result = await Scanner(catalog: catalog, denylist: denylist).scan()
        printVolume(result.volume)
        printGroups(result)
        printTotals(result)

        guard dryRun else { return }
        print("\n— Próba na sucho —")
        let executor = CleanupExecutor(denylist: denylist, dryRun: true)
        let targets = result.findings(in: .safe).filter(\.isActionable)
        for outcome in executor.execute(targets).outcomes {
            print("  \(outcome.ruleID): \(outcome.result)")
        }
    }

    /// Real, single-rule cleanup. Deliberately narrow: names one rule, refuses anything that is
    /// not in the safe tier, and prints where every item went. This is how the executor gets
    /// exercised against a real cache instead of a temporary directory built by a test.
    static func clean(ruleID: String, thenUndo: Bool) async throws {
        let catalog = try RuleCatalog.bundled()
        let denylist = try Denylist.bundled()
        let result = await Scanner(catalog: catalog, denylist: denylist).scan()

        guard let finding = result.findings(in: .safe).first(where: { $0.rule.id == ruleID }) else {
            FileHandle.standardError.write(
                Data("Brak reguły '\(ruleID)' w warstwie bezpiecznej\n".utf8))
            exit(1)
        }
        guard finding.isActionable else {
            FileHandle.standardError.write(
                Data("Reguła zablokowana: \(finding.blockedReason ?? "nieznany powód")\n".utf8))
            exit(1)
        }

        print("\(finding.rule.title) — oczekiwane \(bytes(finding.reclaimableBytes))")
        let executor = CleanupExecutor(denylist: denylist)
        let report = executor.execute([finding])

        for outcome in report.outcomes {
            print("  \(outcome.ruleID): \(outcome.result)")
        }
        if report.trashedBytes > 0 {
            print(
                "Do Kosza: \(bytes(report.trashedBytes)) w \(report.undoMap.count) pozycjach "
                    + "— miejsce wróci po opróżnieniu Kosza")
        }
        print("Zwolnione teraz: \(bytes(report.measuredFreedBytes))")

        guard thenUndo else { return }
        let failures = executor.undo(report.undoMap)
        print(failures.isEmpty ? "Cofnięto wszystko" : "Cofnięcie nieudane: \(failures)")
    }

    /// Read-only report for one project folder. Exists for the same reason `--clean` does:
    /// a sweep that has only ever run against a fixture directory is untested.
    static func projects(root: String, sweepID: String? = nil, thenUndo: Bool = false) throws {
        let denylist = try Denylist.bundled()
        let catalog = try SweepCatalog.bundled()

        let defects = catalog.defects()
        guard defects.isEmpty else {
            for defect in defects {
                FileHandle.standardError.write(Data("DEFEKT: \(defect)\n".utf8))
            }
            exit(1)
        }

        let started = Date()
        let result = ProjectSweeper(catalog: catalog, denylist: denylist)
            .sweep(root: root, targetIDs: Set(catalog.targets.map(\.id)))

        if let rejection = result.rejection {
            FileHandle.standardError.write(Data("Folder odrzucony: \(rejection)\n".utf8))
            exit(1)
        }

        print("\(result.root) — \(result.projectCount) projektów")
        if result.wasTruncated {
            print("UWAGA: przerwano na limicie katalogów, lista jest niepełna")
        }

        var perTarget: [String: (count: Int, bytes: Int64)] = [:]
        for candidate in result.candidates {
            perTarget[candidate.targetID, default: (0, 0)].count += 1
            perTarget[candidate.targetID, default: (0, 0)].bytes += candidate.reclaimableBytes
        }
        for target in catalog.targets {
            guard let entry = perTarget[target.id] else { continue }
            print("  \(target.label): \(entry.count) × — \(bytes(entry.bytes))")
        }

        let total = result.candidates.reduce(Int64(0)) { $0 + $1.reclaimableBytes }
        print("Razem do odzyskania: do \(bytes(total))")
        print("Czas: \(String(format: "%.1f", Date().timeIntervalSince(started))) s")

        guard let sweepID else { return }
        try sweepClean(
            result: result, catalog: catalog, denylist: denylist, sweepID: sweepID,
            thenUndo: thenUndo)
    }

    /// Real, single-target sweep on the smallest candidate found. Deliberately the smallest:
    /// the point is to exercise the executor against a real project, not to reclaim space.
    private static func sweepClean(
        result: SweepResult, catalog: SweepCatalog, denylist: Denylist, sweepID: String,
        thenUndo: Bool
    ) throws {
        guard let target = catalog.target(id: sweepID) else {
            FileHandle.standardError.write(Data("Nie ma reguły sprzątania '\(sweepID)'\n".utf8))
            exit(1)
        }
        guard
            let candidate = result.candidates
                .filter({ $0.targetID == sweepID })
                .min(by: { $0.reclaimableBytes < $1.reclaimableBytes })
        else {
            FileHandle.standardError.write(Data("Nic nie znaleziono dla '\(sweepID)'\n".utf8))
            exit(1)
        }

        print("\n— Sprzątanie \(target.label) w \(candidate.projectName) —")
        print("Ścieżka: \(candidate.path) (\(bytes(candidate.reclaimableBytes)))")

        let executor = CleanupExecutor(denylist: denylist)
        let report = executor.execute(
            [], sweeps: [SweepInstruction(target: target, candidate: candidate)])

        for outcome in report.outcomes {
            print("  \(outcome.ruleID): \(outcome.result)")
        }
        if report.trashedBytes > 0 {
            print("Do Kosza: \(bytes(report.trashedBytes)) — miejsce wróci po opróżnieniu Kosza")
        }

        guard thenUndo else { return }
        let failures = executor.undo(report.undoMap)
        print(failures.isEmpty ? "Cofnięto wszystko" : "Cofnięcie nieudane: \(failures)")
    }

    private static func printVolume(_ volume: VolumeStats) {
        print("Dysk: \(bytes(volume.used)) z \(bytes(volume.total)) zajęte")
        print("  wolne wg Findera:  \(bytes(volume.availableForImportantUsage))")
        print("  wolne teraz:       \(bytes(volume.availableNow))")
        if volume.purgeable > 0 {
            print("  usuwalne przez system: \(bytes(volume.purgeable)) (snapshoty, iCloud)")
        }
        print("")
    }

    private static func printGroups(_ result: ScanResult) {
        for group in result.groups where group.totalMeasuredBytes > 0 {
            print("\(group.app) — \(bytes(group.totalMeasuredBytes))")
            for finding in group.findings where finding.reclaimableBytes > 0 {
                let marker =
                    switch finding.rule.tier {
                    case .safe: "✓"
                    case .caveat: "!"
                    case .protected: "🔒"
                    }
                let status = finding.blockedReason.map { " [\($0)]" } ?? ""
                let size = bytes(finding.reclaimableBytes)
                let padding = String(repeating: " ", count: max(0, 10 - size.count))
                print("  \(marker) \(padding)\(size)  \(finding.rule.title)\(status)")
            }
        }
    }

    private static func printTotals(_ result: ScanResult) {
        let caveat = result.findings(in: .caveat).filter(\.isActionable)
            .reduce(Int64(0)) { $0 + $1.reclaimableBytes }
        let reported = result.findings(in: .protected)
            .reduce(Int64(0)) { $0 + $1.reclaimableBytes }

        print("")
        print("Do odzyskania w warstwie bezpiecznej: do \(bytes(result.safeReclaimableBytes))")
        print("Dodatkowo z zastrzeżeniem:            do \(bytes(caveat))")
        print("Chronione (tylko raport):             \(bytes(reported))")
        print("Czas skanowania: \(String(format: "%.1f", result.duration)) s")
    }

    private static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: value)
    }
}
