import Foundation

/// Graft points where the writable Data volume is stitched into the sealed System volume.
///
/// These are boundaries, not forbidden paths: `/Users` and `/private` are firmlinks, so putting
/// them on the denylist would lock the app out of everything it exists to clean. The rule is
/// narrower — a traversal must never *descend into* a graft point, because that means it has
/// wandered out of the subtree it was given.
public struct FirmlinkBoundaries: Sendable {

    public static let systemPath = "/usr/share/firmlinks"

    private let paths: Set<String>

    public init(paths: [String]) {
        self.paths = Set(paths.map(FilePath.lexical))
    }

    public func contains(_ path: String) -> Bool {
        paths.contains(FilePath.lexical(path))
    }

    public var isEmpty: Bool { paths.isEmpty }

    /// Reads the live map. Each line is `<path>\t<system-relative path>`; only the first
    /// column matters here. A missing or unreadable file yields an empty set — the other
    /// guards still apply, so this degrades rather than failing the scan.
    public static func system(at path: String = systemPath) -> FirmlinkBoundaries {
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else {
            return FirmlinkBoundaries(paths: [])
        }
        let parsed =
            contents
            .split(separator: "\n")
            .compactMap { line -> String? in
                guard let first = line.split(separator: "\t").first else { return nil }
                let trimmed = first.trimmingCharacters(in: .whitespaces)
                return trimmed.hasPrefix("/") ? trimmed : nil
            }
        return FirmlinkBoundaries(paths: parsed)
    }
}
