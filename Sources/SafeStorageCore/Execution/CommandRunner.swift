import Foundation

public struct CommandResult: Sendable, Equatable {
    public let exitCode: Int32
    public let standardOutput: String
    public let standardError: String

    public var succeeded: Bool { exitCode == 0 }

    public init(exitCode: Int32, standardOutput: String = "", standardError: String = "") {
        self.exitCode = exitCode
        self.standardOutput = standardOutput
        self.standardError = standardError
    }
}

public protocol CommandExecuting: Sendable {
    func run(executable: String, arguments: [String], timeout: TimeInterval) throws -> CommandResult
}

/// Runs a tool's own cleanup command.
///
/// Several caches cannot be cleared correctly by deleting files: Go marks its module cache
/// read-only so `rm -rf` fails outright, pnpm hard-links `node_modules` out of its store, and
/// Docker owns its space inside a VM disk the filesystem cannot reach. For those the official
/// command is not a convenience, it is the only correct method.
///
/// The executable is always an absolute path and never a shell. This app runs with Full Disk
/// Access, and handing a shell string to a process with those privileges is the documented way
/// to turn a cleaner into a privilege-escalation vector.
public struct SystemCommandRunner: CommandExecuting {

    public enum Failure: Error, Equatable {
        case notAbsolutePath(String)
        case notExecutable(String)
        case timedOut(String)
        case launchFailed(String)
        /// The queue item was stopped while the tool was still working.
        case cancelled(String)
    }

    public static let defaultTimeout: TimeInterval = 300

    public init() {}

    public func run(
        executable: String, arguments: [String], timeout: TimeInterval = defaultTimeout
    ) throws -> CommandResult {
        guard executable.hasPrefix("/") else { throw Failure.notAbsolutePath(executable) }
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw Failure.notExecutable(executable)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        // A deliberately minimal environment. Inheriting the user's shell environment would
        // let a stray CDPATH, NODE_OPTIONS or PATH entry change what these tools do.
        process.environment = [
            "HOME": NSHomeDirectory(),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8",
        ]

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        // Drained in the background rather than with `readDataToEndOfFile`. That call returns only
        // once the child closes the pipe, so reading first meant this thread sat in the read and
        // never reached the loop below: neither the timeout nor a stop request could fire. A tool
        // that fills the 64 KB pipe buffer still cannot deadlock, because these keep emptying it.
        let output = Buffer()
        let errorOutput = Buffer()
        drain(outputPipe.fileHandleForReading, into: output)
        drain(errorPipe.fileHandleForReading, into: errorOutput)

        do {
            try process.run()
        } catch {
            throw Failure.launchFailed("\(executable): \(error.localizedDescription)")
        }

        let deadline = Date().addingTimeInterval(timeout)
        var wasCancelled = false
        while process.isRunning && Date() < deadline {
            if Task.isCancelled {
                wasCancelled = true
                break
            }
            usleep(50_000)
        }

        let overran = process.isRunning
        if overran {
            // SIGTERM, not SIGKILL: every tool here is a package manager part-way through its own
            // store, and the graceful signal is the one that lets it release its locks.
            process.terminate()
        }
        process.waitUntilExit()
        finish(outputPipe.fileHandleForReading, into: output)
        finish(errorPipe.fileHandleForReading, into: errorOutput)

        if overran {
            throw wasCancelled ? Failure.cancelled(executable) : Failure.timedOut(executable)
        }
        return CommandResult(
            exitCode: process.terminationStatus,
            standardOutput: output.text,
            standardError: errorOutput.text
        )
    }

    private func drain(_ handle: FileHandle, into buffer: Buffer) {
        handle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            buffer.append(chunk)
        }
    }

    /// Detaches the handler and takes whatever it had not picked up yet.
    private func finish(_ handle: FileHandle, into buffer: Buffer) {
        handle.readabilityHandler = nil
        if let rest = try? handle.readToEnd() { buffer.append(rest) }
    }

    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func append(_ chunk: Data) { lock.withLock { data.append(chunk) } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }
}
