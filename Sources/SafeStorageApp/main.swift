import Foundation
import SafeStorageCore

// The menu bar shell arrives in M4. Until then the executable runs a read-only dry run,
// which is also how the catalog gets verified against a real machine.

func format(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    return formatter.string(fromByteCount: bytes)
}

let catalog = try RuleCatalog.bundled()
let denylist = try Denylist.bundled()

let defects = catalog.defects(against: denylist)
guard defects.isEmpty else {
    for defect in defects { FileHandle.standardError.write(Data("DEFEKT: \(defect)\n".utf8)) }
    exit(1)
}

print("Katalog: \(catalog.rules.count) reguł, \(denylist.entries.count) ścieżek chronionych")
print("Skanowanie…\n")

let result = await Scanner(catalog: catalog, denylist: denylist).scan()

let volume = result.volume
print("Dysk: \(format(volume.used)) z \(format(volume.total)) zajęte")
print("  wolne wg Findera:  \(format(volume.availableForImportantUsage))")
print("  wolne teraz:       \(format(volume.availableNow))")
if volume.purgeable > 0 {
    print("  w tym usuwalne przez system: \(format(volume.purgeable)) (snapshoty, iCloud)")
}
print("")

for group in result.groups where group.totalMeasuredBytes > 0 {
    print("\(group.app) — \(format(group.totalMeasuredBytes))")
    for finding in group.findings where finding.reclaimableBytes > 0 {
        let tier =
            switch finding.rule.tier {
            case .safe: "✓"
            case .caveat: "!"
            case .protected: "🔒"
            }
        let status = finding.blockedReason.map { " [\($0)]" } ?? ""
        print(
            "  \(tier) \(format(finding.reclaimableBytes).padded(to: 10)) "
                + "\(finding.rule.title)\(status)")
    }
}

print("")
print("Do odzyskania w warstwie bezpiecznej: do \(format(result.safeReclaimableBytes))")
let caveat = result.findings(in: .caveat).filter(\.isActionable)
    .reduce(Int64(0)) { $0 + $1.reclaimableBytes }
print("Dodatkowo z zastrzeżeniem:            do \(format(caveat))")
let reported = result.findings(in: .protected).reduce(Int64(0)) { $0 + $1.reclaimableBytes }
print("Chronione (tylko raport):             \(format(reported))")
print("Czas skanowania: \(String(format: "%.1f", result.duration)) s")

extension String {
    fileprivate func padded(to width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}
