import Foundation

/// Walks a directory once and reports what could be reclaimed from it.
///
/// Everything the walk needs is prefetched in a single `includingPropertiesForKeys:` array,
/// because those values are cached on the returned URLs — asking for them afterwards, or
/// calling `attributesOfItem(atPath:)` per file, turns one stat per item into several.
public struct DirectoryMeasurer: Sendable {

    public struct Measurement: Sendable, Equatable {
        /// Bytes actually occupied on disk, which is what deleting the item gives back.
        public var allocatedSize: Int64 = 0
        /// Sum of file contents. Useful for tests and for explaining sparse files.
        public var logicalSize: Int64 = 0
        public var fileCount: Int = 0
        public var directoryCount: Int = 0
        /// Most recent modification anywhere in the tree, for the age gate.
        public var newestModification: Date?
        /// Items the guard refused, grouped by reason, so the UI can explain a short count.
        public var refusals: [String: Int] = [:]
        /// True when at least one item had more than one link, meaning the reported size is
        /// an upper bound on what deletion will actually free.
        public var containsMultiLinkedFiles = false

        public var isEmpty: Bool { fileCount == 0 && directoryCount == 0 }
    }

    private static let prefetchedKeys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey, .isVolumeKey, .isPackageKey,
        .volumeURLKey, .fileIdentifierKey, .linkCountKey,
        .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey,
        .contentModificationDateKey,
    ]

    public init() {}

    /// Measures `root` in full. Items rejected by `pathGuard` are counted and skipped without
    /// descending into them; a read error on one subtree never aborts the rest of the walk.
    public func measure(
        root: URL,
        pathGuard: PathGuard,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> Measurement {
        var measurement = Measurement()

        if let rejection = pathGuard.check(root) {
            measurement.refusals[Self.label(for: rejection), default: 0] += 1
            return measurement
        }

        // A per-instance FileManager: the shared one is not safe to use across threads
        // once a delegate is involved, and this type is meant to run concurrently per root.
        let fileManager = FileManager()
        guard
            let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: Self.prefetchedKeys,
                options: [.skipsPackageDescendants],
                errorHandler: { _, _ in true }
            )
        else {
            return measurement
        }

        var countedIdentities = Set<UInt64>()

        let keySet = Set(Self.prefetchedKeys)

        for case let url as URL in enumerator {
            if isCancelled() { break }

            // Values were prefetched by the enumerator and are cached on the URL, so this
            // reads them rather than issuing another stat.
            guard let values = try? url.resourceValues(forKeys: keySet) else {
                measurement.refusals["unreadable", default: 0] += 1
                enumerator.skipDescendants()
                continue
            }

            if let rejection = pathGuard.checkDescendant(url, values: values, mode: .traversal) {
                measurement.refusals[Self.label(for: rejection), default: 0] += 1
                enumerator.skipDescendants()
                continue
            }

            if values.isDirectory == true {
                measurement.directoryCount += 1
                Self.advance(&measurement.newestModification, with: values.contentModificationDate)
                continue
            }

            measurement.fileCount += 1
            Self.advance(&measurement.newestModification, with: values.contentModificationDate)

            // A file with several links is only freed when the last link goes. Count its
            // bytes once so the estimate does not promise space that will not appear.
            if (values.linkCount ?? 1) > 1 {
                measurement.containsMultiLinkedFiles = true
                if let identity = values.fileIdentifier,
                    !countedIdentities.insert(identity).inserted
                {
                    continue
                }
            }

            measurement.allocatedSize += Int64(
                values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
            measurement.logicalSize += Int64(values.fileSize ?? 0)
        }

        return measurement
    }

    private static func advance(_ newest: inout Date?, with candidate: Date?) {
        guard let candidate else { return }
        if let current = newest {
            if candidate > current { newest = candidate }
        } else {
            newest = candidate
        }
    }

    private static func label(for rejection: PathGuard.Rejection) -> String {
        switch rejection {
        case .notFound: "notFound"
        case .outsideRoot: "outsideRoot"
        case .symbolicLink: "symbolicLink"
        case .aliasFile: "aliasFile"
        case .volumeBoundary: "volumeBoundary"
        case .denied: "denied"
        }
    }
}
