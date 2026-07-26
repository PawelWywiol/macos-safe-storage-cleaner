import Foundation

/// Identifies a process that must not be running when a rule's paths are touched.
public struct ProcessMatcher: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable {
        /// GUI application, matched on its bundle identifier — never on its localized name.
        case bundleIdentifier
        /// Daemon or CLI process, matched on a prefix of its executable path.
        case executablePath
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

    public init(bundleIdentifiers: Set<String> = [], executablePaths: [String] = []) {
        self.bundleIdentifiers = bundleIdentifiers
        self.executablePaths = executablePaths
    }

    public func isRunning(_ matcher: ProcessMatcher) -> Bool {
        switch matcher.kind {
        case .bundleIdentifier:
            return bundleIdentifiers.contains(matcher.value)
        case .executablePath:
            return executablePaths.contains { $0.hasPrefix(matcher.value) }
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
}

/// Reads the live process table without spawning anything.
///
/// `ps` and `pgrep` are deliberately not used: this app runs with Full Disk Access, and
/// spawning a shell from such a process is the documented privilege-inheritance vector.
public struct SystemProcessInspector: ProcessInspector {

    private let includeExecutablePaths: Bool

    public init(includeExecutablePaths: Bool = true) {
        self.includeExecutablePaths = includeExecutablePaths
    }

    public func snapshot() -> ProcessSnapshot {
        ProcessSnapshot(
            bundleIdentifiers: Self.runningBundleIdentifiers(),
            executablePaths: includeExecutablePaths ? Self.runningExecutablePaths() : []
        )
    }

    /// GUI applications. Resolved through the workspace so sandboxed and helper apps are
    /// reported the same way Finder sees them.
    static func runningBundleIdentifiers() -> Set<String> {
        WorkspaceBridge.runningBundleIdentifiers()
    }

    /// Every process the current user can see, by absolute executable path.
    /// `NSWorkspace` misses daemons, LaunchAgents and CLI processes; `libproc` does not.
    static func runningExecutablePaths() -> [String] {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [] }

        var pids = [pid_t](repeating: 0, count: Int(capacity))
        let byteCount = capacity * Int32(MemoryLayout<pid_t>.size)
        let written = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, byteCount)
        }
        guard written > 0 else { return [] }

        var paths: [String] = []
        paths.reserveCapacity(Int(written))
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        for pid in pids.prefix(Int(written)) where pid > 0 {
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
}
