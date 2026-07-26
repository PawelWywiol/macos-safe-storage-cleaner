import SafeStorageCore
import SwiftUI

/// The two numbers that matter, plus the one that always confuses people.
struct DiskSummaryView: View {
    let volume: VolumeStats
    let reclaimable: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text(Format.bytes(volume.availableForImportantUsage))
                    .font(.system(size: 26, weight: .medium, design: .rounded))
                    .monospacedDigit()
                Text("wolne z \(Format.bytes(volume.total))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            capacityBar

            if reclaimable > 0 {
                // "up to", not a promise: APFS clones share blocks and no public API reveals
                // that sharing, so the measured total is an upper bound by construction.
                Text("Do odzyskania: do \(Format.bytes(reclaimable))")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.tint)
            }

            if volume.purgeable > 0 {
                Text(
                    "\(Format.bytes(volume.purgeable)) trzymają snapshoty Time Machine i pliki "
                        + "iCloud — macOS zwalnia je sam, gdy zabraknie miejsca."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var capacityBar: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let usedFraction = volume.usedFraction
            let reclaimableFraction =
                volume.total > 0 ? min(Double(reclaimable) / Double(volume.total), usedFraction) : 0

            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(.secondary)
                    .frame(width: width * usedFraction)
                // The reclaimable slice sits at the trailing edge of the used region, so it
                // reads as "this part of what is used could go away".
                Capsule()
                    .fill(.tint)
                    .frame(width: width * reclaimableFraction)
                    .offset(x: width * (usedFraction - reclaimableFraction))
            }
        }
        .frame(height: 6)
    }
}
