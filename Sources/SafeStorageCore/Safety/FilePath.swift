import Foundation

/// Path normalization that does not rely on Foundation's `standardizedFileURL` or
/// `NSString.standardizingPath`. Both of those silently strip a leading `/private`,
/// which would make an otherwise-correct containment check disagree with itself
/// depending on how the caller happened to spell the path.
enum FilePath {

    /// Lexical canonical form: tilde expanded, `.` and `..` resolved textually,
    /// duplicate and trailing separators removed. Never touches the filesystem.
    static func lexical(_ raw: String) -> String {
        var path = raw
        if path == "~" || path.hasPrefix("~/") {
            path = NSString(string: path).expandingTildeInPath
        }
        guard path.hasPrefix("/") else { return path }

        var stack: [Substring] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..": if !stack.isEmpty { stack.removeLast() }
            default: stack.append(component)
            }
        }
        return "/" + stack.joined(separator: "/")
    }

    /// True canonical form via `realpath(3)`: every symlink resolved, verified to exist.
    /// Returns nil when the path does not exist.
    static func real(_ raw: String) -> String? {
        guard let resolved = Darwin.realpath(lexical(raw), nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Whether `candidate` is `container` or sits underneath it.
    /// Compares whole path components, so `/a/bc` is not treated as being inside `/a/b`.
    static func isAtOrInside(_ candidate: String, _ container: String) -> Bool {
        if candidate == container { return true }
        if container == "/" { return candidate.hasPrefix("/") }
        return candidate.hasPrefix(container + "/")
    }

    /// Whether the item at `path` exists without following a final symlink,
    /// so a dangling symlink still counts as present.
    static func existsWithoutFollowingLinks(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    static func components(_ path: String) -> [String] {
        lexical(path).split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    /// Single-component glob match. `*` never crosses a path separator, so
    /// `AndroidStudio*` matches `AndroidStudio2025.3.2` but not `AndroidStudio/x`.
    static func componentMatches(_ component: String, pattern: String) -> Bool {
        guard pattern.contains("*") else { return component == pattern }
        return fnmatch(pattern, component, FNM_PATHNAME) == 0
    }

    /// Whether `candidate` components are matched by `pattern` components for their full length.
    static func prefixMatches(_ candidate: [String], pattern: [String]) -> Bool {
        guard candidate.count >= pattern.count else { return false }
        return zip(candidate, pattern).allSatisfy { componentMatches($0, pattern: $1) }
    }

    /// Expands a path that may contain `*` into the paths that actually exist.
    ///
    /// A pattern matching nothing yields an empty array, which is how a rule for a tool that
    /// was never installed becomes silently inactive instead of failing.
    static func expandGlob(_ pattern: String) -> [String] {
        let expanded = lexical(pattern)
        guard expanded.contains("*") else {
            return existsWithoutFollowingLinks(expanded) ? [expanded] : []
        }

        var results = glob_t()
        defer { globfree(&results) }
        // GLOB_NOSORT would be faster, but stable ordering keeps the UI from reshuffling.
        guard glob(expanded, GLOB_NOESCAPE, nil, &results) == 0 else { return [] }

        return (0..<Int(results.gl_matchc)).compactMap { index in
            results.gl_pathv[index].map { String(cString: $0) }
        }
    }
}
