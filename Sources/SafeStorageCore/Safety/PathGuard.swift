import Foundation

/// Decides whether a single path may be touched. Every check can only reject — nothing here
/// can grant access that the caller did not already have by choosing an allowlisted root.
///
/// The guard is deliberately paranoid about the difference between what a path *says* and what
/// it *is*: containment is verified both lexically (catching `../` escapes) and against
/// `realpath` (catching escapes through a symlinked parent).
public struct PathGuard: Sendable {

    public enum SetupError: Error, Equatable {
        case rootDoesNotExist(String)
        case rootIsNotADirectory(String)
        case rootIsDenied(String, reason: String)
    }

    public enum Rejection: Error, Equatable, Sendable {
        case notFound
        case outsideRoot
        case symbolicLink
        case aliasFile
        case volumeBoundary
        case denied(reason: String)
    }

    /// Canonical form of the allowlisted root, as spelled by the caller and as resolved on disk.
    public let rootLexical: String
    public let rootReal: String

    private let denylist: Denylist
    /// Only the entries that can possibly match under this root, so the per-file check during
    /// a large walk stays cheap.
    private let scopedDenylist: Denylist
    private let firmlinks: FirmlinkBoundaries
    private let rootVolume: URL?

    public init(root: URL, denylist: Denylist, firmlinks: FirmlinkBoundaries) throws {
        let lexical = FilePath.lexical(root.path)

        if let violation = denylist.violation(for: lexical, mode: .traversal) {
            throw SetupError.rootIsDenied(lexical, reason: violation.reason)
        }
        guard let real = FilePath.real(lexical) else {
            throw SetupError.rootDoesNotExist(lexical)
        }
        var info = stat()
        guard stat(real, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw SetupError.rootIsNotADirectory(lexical)
        }

        self.rootLexical = lexical
        self.rootReal = real
        self.denylist = denylist
        self.scopedDenylist = denylist.scopedToTraversal(under: real)
        self.firmlinks = firmlinks
        self.rootVolume = try? URL(fileURLWithPath: real)
            .resourceValues(forKeys: [.volumeURLKey]).volume
    }

    /// Returns the reason the path is refused, or nil when it may be used.
    public func check(_ url: URL, mode: Denylist.Mode = .traversal) -> Rejection? {
        let lexical = FilePath.lexical(url.path)

        if let violation = denylist.violation(for: lexical, mode: mode) {
            return .denied(reason: violation.reason)
        }
        // Checked against both spellings of the root: Foundation hands out URLs with and
        // without the `/private` prefix for the same directory depending on how they were
        // produced, and a lexical mismatch there would reject legitimate children.
        // A `../` climb still fails both, which is what this check exists for.
        guard
            FilePath.isAtOrInside(lexical, rootLexical) || FilePath.isAtOrInside(lexical, rootReal)
        else { return .outsideRoot }
        guard FilePath.existsWithoutFollowingLinks(lexical) else { return .notFound }

        let values = try? URL(fileURLWithPath: lexical).resourceValues(
            forKeys: [.isSymbolicLinkKey, .isAliasFileKey, .isVolumeKey, .volumeURLKey])

        // Order matters: macOS reports a symlink as an alias file too, and "symlink" is the
        // more precise diagnosis.
        if values?.isSymbolicLink == true { return .symbolicLink }
        if values?.isAliasFile == true { return .aliasFile }
        if values?.isVolume == true { return .volumeBoundary }
        if firmlinks.contains(lexical) { return .volumeBoundary }

        guard let real = FilePath.real(lexical) else { return .notFound }
        guard FilePath.isAtOrInside(real, rootReal) else { return .outsideRoot }
        if firmlinks.contains(real) { return .volumeBoundary }
        if let violation = denylist.violation(for: real, mode: mode) {
            return .denied(reason: violation.reason)
        }
        if let rootVolume, let itemVolume = values?.volume, itemVolume != rootVolume {
            return .volumeBoundary
        }
        return nil
    }

    public func permits(_ url: URL, mode: Denylist.Mode = .traversal) -> Bool {
        check(url, mode: mode) == nil
    }

    /// Cheap check for an item reached by walking down from an already-verified directory.
    ///
    /// Skips the `realpath` call, which dominates the cost of a large scan — one syscall-heavy
    /// resolution per file adds up to minutes over a multi-gigabyte cache. That is sound here:
    /// the only way an item inside a verified directory can point outside the root is by being
    /// a symlink, an alias, or a mount point, and all three are rejected outright below.
    /// Symlinked *parents* are impossible because the walk refuses to descend into them.
    public func checkDescendant(
        _ url: URL, values: URLResourceValues?, mode: Denylist.Mode
    )
        -> Rejection?
    {
        if let violation = scopedDenylist.violation(for: url.path, mode: mode) {
            return .denied(reason: violation.reason)
        }
        if values?.isSymbolicLink == true { return .symbolicLink }
        if values?.isAliasFile == true { return .aliasFile }
        if values?.isVolume == true { return .volumeBoundary }
        if firmlinks.contains(FilePath.lexical(url.path)) { return .volumeBoundary }
        if let rootVolume, let itemVolume = values?.volume, itemVolume != rootVolume {
            return .volumeBoundary
        }
        return nil
    }
}
