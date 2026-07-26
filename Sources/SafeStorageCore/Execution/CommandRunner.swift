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

        do {
            try process.run()
        } catch {
            throw Failure.launchFailed("\(executable): \(error.localizedDescription)")
        }

        // Read before waiting: a tool that fills the pipe buffer would otherwise block
        // forever while we wait for it to exit.
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            usleep(50_000)
        }
        if process.isRunning {
            process.terminate()
            throw Failure.timedOut(executable)
        }
        process.waitUntilExit()

        return CommandResult(
            exitCode: process.terminationStatus,
            standardOutput: String(decoding: outputData, as: UTF8.self),
            standardError: String(decoding: errorData, as: UTF8.self)
        )
    }
}
