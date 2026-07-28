import Foundation

/// A folder the user nominated as "my projects live here".
///
/// This is the only place in the app where the user, rather than the catalog, chooses what gets
/// walked — so it is the only place where a mistake can point the cleaner somewhere new. Every
/// restriction below exists to make the damage from a mis-click bounded and obvious rather than
/// silent: the folder has to be inside the home directory, below its top level, outside
/// `~/Library`, and clear of the denylist.
public enum ProjectRoot {

    public enum Rejection: Equatable, Sendable, CustomStringConvertible {
        case notFound
        case notADirectory
        case symbolicLink
        case outsideHome
        case homeItself
        case insideLibrary
        case denied(reason: String)
        case volumeBoundary

        public var description: String {
            switch self {
            case .notFound: "Ten folder już nie istnieje"
            case .notADirectory: "To nie jest folder"
            case .symbolicLink: "To dowiązanie symboliczne — wskaż folder docelowy"
            case .outsideHome: "Tylko foldery w katalogu domowym"
            case .homeItself: "Cały katalog domowy to za dużo — wskaż konkretny folder"
            case .insideLibrary: "~/Library nie zawiera projektów"
            case .denied(let reason): "Folder chroniony: \(reason)"
            case .volumeBoundary: "Punkt montowania innego wolumenu"
            }
        }
    }

    /// How deep below the chosen folder the walk looks for projects. Deep enough for
    /// `~/code/org/repo/packages/app`, shallow enough that a mis-chosen root cannot turn into
    /// an unbounded walk of the whole home directory.
    public static let maximumDepth = 6

    /// Upper bound on directories visited per root. A safety valve, not a tuning knob: a walk
    /// that hits it has almost certainly been pointed somewhere it should not have been.
    public static let maximumVisitedDirectories = 40_000

    /// Returns the reason the folder may not be used, or nil when it may.
    public static func rejection(
        for rawPath: String,
        denylist: Denylist,
        firmlinks: FirmlinkBoundaries = .system(),
        home: String = NSHomeDirectory()
    ) -> Rejection? {
        let path = FilePath.lexical(rawPath)
        let home = FilePath.lexical(home)

        guard path != home else { return .homeItself }
        guard FilePath.isAtOrInside(path, home) else { return .outsideHome }
        if FilePath.isAtOrInside(path, home + "/Library") { return .insideLibrary }
        if let violation = denylist.violation(for: path, mode: .traversal) {
            return .denied(reason: violation.reason)
        }

        var info = stat()
        guard lstat(path, &info) == 0 else { return .notFound }
        if (info.st_mode & S_IFMT) == S_IFLNK { return .symbolicLink }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return .notADirectory }
        if firmlinks.contains(path) { return .volumeBoundary }

        // Resolved separately: a folder reached through a symlinked parent has a real path that
        // may leave the home directory entirely.
        guard let real = FilePath.real(path) else { return .notFound }
        guard real == home || FilePath.isAtOrInside(real, home) else { return .outsideHome }
        if real == home { return .homeItself }
        if let violation = denylist.violation(for: real, mode: .traversal) {
            return .denied(reason: violation.reason)
        }
        return nil
    }

    public static func isUsable(
        _ path: String, denylist: Denylist, firmlinks: FirmlinkBoundaries = .system()
    ) -> Bool {
        rejection(for: path, denylist: denylist, firmlinks: firmlinks) == nil
    }
}
