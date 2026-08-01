import Foundation

/// Identifies a process that must not be running when a rule's paths are touched.
public struct ProcessMatcher: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable {
        /// GUI application, matched on its bundle identifier — never on its localized name.
        case bundleIdentifier
        /// Daemon or CLI process, matched on a **prefix of its absolute executable path**.
        /// Right for app bundles (`/Applications/Docker.app/`); wrong for anything installed
        /// under a path that varies per machine.
        case executablePath
        /// Exact match on the executable's file name.
        ///
        /// Exact, not substring, on purpose: matching "biome" as a substring would also hit
        /// Apple's `biomed`, an unrelated system daemon, and permanently block the rule.
        case executableName
        /// Substring of the full command line.
        ///
        /// The only way to identify a JVM daemon: a Gradle daemon's executable is `java`,
        /// indistinguishable from any other Java process except by its arguments.
        case commandLine
    }

    public let kind: Kind
    public let value: String
    public let displayName: String

    public init(kind: Kind, value: String, displayName: String) {
        self.kind = kind
        self.value = value
        self.displayName = displayName
    }
}

public struct ProcessSnapshot: Sendable, Equatable {
    public let bundleIdentifiers: Set<String>
    public let executablePaths: [String]
    /// Full command lines, only collected when a rule actually needs them — reading argv for
    /// every process is far more expensive than reading executable paths.
    public let commandLines: [String]

    public init(
        bundleIdentifiers: Set<String> = [],
        executablePaths: [String] = [],
        commandLines: [String] = []
    ) {
        self.bundleIdentifiers = bundleIdentifiers
        self.executablePaths = executablePaths
        self.commandLines = commandLines
    }

    public func isRunning(_ matcher: ProcessMatcher) -> Bool {
        switch matcher.kind {
        case .bundleIdentifier:
            return bundleIdentifiers.contains(matcher.value)
        case .executablePath:
            return executablePaths.contains { $0.hasPrefix(matcher.value) }
        case .executableName:
            return executablePaths.contains { ($0 as NSString).lastPathComponent == matcher.value }
        case .commandLine:
            return commandLines.contains { $0.contains(matcher.value) }
        }
    }
}

/// Supplies the set of processes currently alive. Abstracted so the safety rules can be
/// tested without launching real applications.
public protocol ProcessInspector: Sendable {
    func snapshot() -> ProcessSnapshot
}

public struct ProcessGuard: Sendable {
    private let inspector: ProcessInspector

    public init(inspector: ProcessInspector) {
        self.inspector = inspector
    }

    /// Which of the required-to-be-quit processes are running right now.
    ///
    /// Must be called immediately before deletion, not at scan time: the user may have
    /// launched the app in between, and a live LevelDB or SQLite WAL is exactly what
    /// turns a safe cleanup into data loss.
    public func blockers(among matchers: [ProcessMatcher]) -> [ProcessMatcher] {
        guard !matchers.isEmpty else { return [] }
        let snapshot = inspector.snapshot()
        return matchers.filter(snapshot.isRunning)
    }

    /// The mirror image: which required processes are **not** running.
    ///
    /// Some rules delegate to a tool's own daemon — `docker system prune` talks to the Docker
    /// engine, it does not delete files. With the daemon down the command cannot work, so the
    /// row must say "start Docker" instead of offering gigabytes it has no way to reclaim.
    public func missing(among matchers: [ProcessMatcher]) -> [ProcessMatcher] {
        guard !matchers.isEmpty else { return [] }
        let snapshot = inspector.snapshot()
        return matchers.filter { !snapshot.isRunning($0) }
    }
}

/// Reads the live process table without spawning anything.
///
/// `ps` and `pgrep` are deliberately not used: this app runs with Full Disk Access, and
/// spawning a shell from such a process is the documented privilege-inheritance vector.
public struct SystemProcessInspector: ProcessInspector {

    private let includeExecutablePaths: Bool
    private let includeCommandLines: Bool

    public init(includeExecutablePaths: Bool = true, includeCommandLines: Bool = true) {
        self.includeExecutablePaths = includeExecutablePaths
        self.includeCommandLines = includeCommandLines
    }

    public func snapshot() -> ProcessSnapshot {
        let pids = includeExecutablePaths || includeCommandLines ? Self.allProcessIDs() : []
        return ProcessSnapshot(
            bundleIdentifiers: Self.runningBundleIdentifiers(),
            executablePaths: includeExecutablePaths ? Self.executablePaths(of: pids) : [],
            commandLines: includeCommandLines ? Self.commandLines(of: pids) : []
        )
    }

    /// GUI applications. Resolved through the workspace so sandboxed and helper apps are
    /// reported the same way Finder sees them.
    static func runningBundleIdentifiers() -> Set<String> {
        WorkspaceBridge.runningBundleIdentifiers()
    }

    /// `NSWorkspace` misses daemons, LaunchAgents and CLI processes; `libproc` does not.
    static func allProcessIDs() -> [pid_t] {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [] }

        var pids = [pid_t](repeating: 0, count: Int(capacity))
        let byteCount = capacity * Int32(MemoryLayout<pid_t>.size)
        let written = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, byteCount)
        }
        guard written > 0 else { return [] }
        return Array(pids.prefix(Int(written)).filter { $0 > 0 })
    }

    static func executablePaths(of pids: [pid_t]) -> [String] {
        var paths: [String] = []
        paths.reserveCapacity(pids.count)
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        for pid in pids {
            let length = buffer.withUnsafeMutableBufferPointer {
                proc_pidpath(pid, $0.baseAddress, UInt32(MAXPATHLEN))
            }
            if length > 0 {
                let bytes = buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
                paths.append(String(decoding: bytes, as: UTF8.self))
            }
        }
        return paths
    }

    /// Full argv per process, via `sysctl(KERN_PROCARGS2)`.
    ///
    /// Needed because a JVM daemon cannot be told apart from any other Java process by its
    /// executable path — only its arguments name it. Reading another user's process arguments
    /// is denied, which simply yields nothing rather than failing.
    static func commandLines(of pids: [pid_t]) -> [String] {
        var argumentMax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        var limitMib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&limitMib, 2, &argumentMax, &size, nil, 0) == 0, argumentMax > 0 else {
            return []
        }

        var results: [String] = []
        results.reserveCapacity(pids.count)
        var buffer = [CChar](repeating: 0, count: Int(argumentMax))

        for pid in pids {
            var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
            var length = Int(argumentMax)
            let status = buffer.withUnsafeMutableBufferPointer {
                sysctl(&mib, 3, $0.baseAddress, &length, nil, 0)
            }
            guard status == 0, length > 4 else { continue }

            // Layout: 4-byte argc, then the exec path, then NUL-separated argv.
            let bytes = buffer.prefix(length).dropFirst(4).map { UInt8(bitPattern: $0) }
            let text = String(decoding: bytes, as: UTF8.self)
                .replacingOccurrences(of: "\0", with: " ")
            results.append(text)
        }
        return results
    }
}
