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
