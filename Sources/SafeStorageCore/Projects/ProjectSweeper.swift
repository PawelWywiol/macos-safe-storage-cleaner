import Foundation

/// One removable artifact found in one project.
public struct SweepCandidate: Sendable, Identifiable, Equatable {
    public let targetID: String
    /// Directory holding the marker file — what a user would call "the project".
    public let projectPath: String
    /// The artifact itself, always `projectPath` + the target's relative path.
    public let path: String
    public let measurement: DirectoryMeasurer.Measurement

    public var id: String { path }
    public var reclaimableBytes: Int64 { measurement.allocatedSize }
    public var projectName: String { (projectPath as NSString).lastPathComponent }

    public init(
        targetID: String, projectPath: String, path: String,
        measurement: DirectoryMeasurer.Measurement
    ) {
        self.targetID = targetID
        self.projectPath = projectPath
        self.path = path
        self.measurement = measurement
    }

    public static func == (lhs: SweepCandidate, rhs: SweepCandidate) -> Bool {
        lhs.path == rhs.path && lhs.targetID == rhs.targetID
    }
}

/// A candidate paired with the target that justified it. The executor needs both: the candidate
/// says what to remove, the target says what has to still be true for that to be allowed.
public struct SweepInstruction: Sendable {
    public let target: SweepTarget
    public let candidate: SweepCandidate

    public init(target: SweepTarget, candidate: SweepCandidate) {
        self.target = target
        self.candidate = candidate
    }
}

public struct SweepResult: Sendable {
    public let root: String
    public let rejection: ProjectRoot.Rejection?
    public let projectCount: Int
    public let candidates: [SweepCandidate]
    /// True when the walk stopped at its directory budget, so the list may be incomplete.
    public let wasTruncated: Bool

    public var isUsable: Bool { rejection == nil }
}

/// Finds regenerable build output inside the user's own project folders.
///
/// Two-step by design. First it locates *projects* — directories holding a marker file such as
/// `package.json` — while refusing to descend into dot-directories, `.git` or anything that is
/// itself a build artifact. Only then does it look for `<project>/<relative path>`. Nothing is
/// ever matched by name alone, which is what separates this from `find -name node_modules -delete`
/// and what makes it impossible to hit a directory that merely shares a name.
public struct ProjectSweeper: Sendable {

    private let catalog: SweepCatalog
    private let denylist: Denylist
    private let firmlinks: FirmlinkBoundaries
    /// Overridable only so tests can build a fixture tree outside the real home directory.
    private let home: String
    private let measurer = DirectoryMeasurer()

    public init(
        catalog: SweepCatalog, denylist: Denylist, firmlinks: FirmlinkBoundaries = .system(),
        home: String = NSHomeDirectory()
    ) {
        self.catalog = catalog
        self.denylist = denylist
        self.firmlinks = firmlinks
        self.home = home
    }

    public func sweep(root rawRoot: String, targetIDs: Set<String>) -> SweepResult {
        let root = FilePath.lexical(rawRoot)

        if let rejection = ProjectRoot.rejection(
            for: root, denylist: denylist, firmlinks: firmlinks, home: home)
        {
            return SweepResult(
                root: root, rejection: rejection, projectCount: 0, candidates: [],
                wasTruncated: false)
        }
        guard
            let pathGuard = try? PathGuard(
                root: URL(fileURLWithPath: root), denylist: denylist, firmlinks: firmlinks)
        else {
            return SweepResult(
                root: root, rejection: .notFound, projectCount: 0, candidates: [],
                wasTruncated: false)
        }

        let targets = catalog.targets(ids: targetIDs)
        let (projects, truncated) = findProjects(under: root, pathGuard: pathGuard)

        var candidates: [SweepCandidate] = []
        for project in projects {
            for target in targets {
                guard hasMarkers(target, in: project) else { continue }
                let path = project + "/" + target.relativePath
                guard isPlainDirectory(path) else { continue }
                guard pathGuard.check(URL(fileURLWithPath: path), mode: .deletion) == nil else {
                    continue
                }
                let measurement = measurer.measure(
                    root: URL(fileURLWithPath: path), pathGuard: pathGuard)
                guard measurement.allocatedSize > 0 else { continue }
                candidates.append(
                    SweepCandidate(
                        targetID: target.id, projectPath: project, path: path,
                        measurement: measurement))
            }
        }

        return SweepResult(
            root: root,
            rejection: nil,
            projectCount: projects.count,
            candidates: Self.removeNested(candidates).sorted {
                $0.reclaimableBytes > $1.reclaimableBytes
            },
            wasTruncated: truncated
        )
    }

    // MARK: - Walk

    /// Breadth-first, depth-capped, budget-capped. Returns every directory that looks like a
    /// project, including nested ones — a monorepo has a `package.json` per workspace.
    private func findProjects(under root: String, pathGuard: PathGuard) -> ([String], Bool) {
        let markerNames = Set(catalog.targets.flatMap(\.markers))
        let pruned = catalog.prunedDirectoryNames

        var projects: [String] = []
        var queue: [(path: String, depth: Int)] = [(root, 0)]
        var visited = 0
        var index = 0

        while index < queue.count {
            let (directory, depth) = queue[index]
            index += 1

            visited += 1
            if visited > ProjectRoot.maximumVisitedDirectories { return (projects, true) }

            guard
                let entries = try? FileManager.default.contentsOfDirectory(
                    at: URL(fileURLWithPath: directory),
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .nameKey],
                    options: [.skipsHiddenFiles])
            else { continue }

            if entries.contains(where: { markerNames.contains($0.lastPathComponent) }) {
                projects.append(directory)
            }
            guard depth < ProjectRoot.maximumDepth else { continue }

            for entry in entries {
                let name = entry.lastPathComponent
                // Projects never live inside a dot-directory or a build artifact, and refusing
                // to enter `node_modules` is what keeps a monorepo walk from visiting the
                // thousands of `package.json` files belonging to dependencies.
                if name.hasPrefix(".") || pruned.contains(name) { continue }
                let values = try? entry.resourceValues(
                    forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                guard pathGuard.check(entry) == nil else { continue }
                queue.append((FilePath.lexical(entry.path), depth + 1))
            }
        }
        return (projects, false)
    }

    private func hasMarkers(_ target: SweepTarget, in project: String) -> Bool {
        target.markers.contains { FilePath.existsWithoutFollowingLinks(project + "/" + $0) }
    }

    /// A real directory, not a symlink to one. `node_modules` is a symlink in some setups, and
    /// trashing it would take the link's destination out of reach without freeing anything.
    private func isPlainDirectory(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// Drops candidates contained in another candidate. Selecting both `node_modules` and
    /// `node_modules/.vite` would otherwise report the same bytes twice and then try to delete
    /// a directory that has already gone to the Trash with its parent.
    static func removeNested(_ candidates: [SweepCandidate]) -> [SweepCandidate] {
        let sorted = candidates.sorted { $0.path.count < $1.path.count }
        var kept: [SweepCandidate] = []
        for candidate in sorted
        where !kept.contains(where: { FilePath.isAtOrInside(candidate.path, $0.path) }) {
            kept.append(candidate)
        }
        return kept
    }
}
