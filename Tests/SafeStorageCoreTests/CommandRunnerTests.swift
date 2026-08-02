import Foundation
import Testing

@testable import SafeStorageCore

/// These run real processes on purpose. The bug they exist to prevent was invisible to a stubbed
/// runner: output was read with `readDataToEndOfFile` before the wait loop, so the thread sat in
/// the read until the child exited and neither the timeout nor a stop request could ever fire.
@Suite("SystemCommandRunner")
struct CommandRunnerTests {

    @Test("Captures output, error output and exit code")
    func capturesStreams() throws {
        let result = try SystemCommandRunner().run(
            executable: "/bin/sh", arguments: ["-c", "echo out; echo err >&2; exit 3"],
            timeout: 10)

        #expect(result.exitCode == 3)
        #expect(!result.succeeded)
        #expect(result.standardOutput.contains("out"))
        #expect(result.standardError.contains("err"))
    }

    /// More than the 64 KB pipe buffer holds. Draining in the background is what keeps this from
    /// deadlocking — the child blocks on a full pipe nobody is emptying otherwise.
    @Test("Output larger than the pipe buffer does not deadlock")
    func largeOutput() throws {
        let result = try SystemCommandRunner().run(
            executable: "/usr/bin/seq", arguments: ["1", "200000"], timeout: 30)

        #expect(result.succeeded)
        #expect(result.standardOutput.utf8.count > 1_000_000)
        #expect(result.standardOutput.hasSuffix("200000\n"))
    }

    @Test("A tool that overruns its timeout is terminated")
    func timeoutTerminates() throws {
        let started = Date()
        #expect(throws: SystemCommandRunner.Failure.timedOut("/bin/sleep")) {
            try SystemCommandRunner().run(
                executable: "/bin/sleep", arguments: ["30"], timeout: 0.3)
        }
        #expect(Date().timeIntervalSince(started) < 5, "the timeout has to actually fire")
    }

    /// What makes "stop this queue item" mean anything: the tool gets SIGTERM instead of being
    /// waited out.
    @Test("Cancelling the task terminates the tool")
    func cancellationTerminates() async throws {
        let started = Date()
        let job = Task.detached { () -> (any Error)? in
            do {
                _ = try SystemCommandRunner().run(
                    executable: "/bin/sleep", arguments: ["30"], timeout: 60)
                return nil
            } catch {
                return error
            }
        }

        try await Task.sleep(for: .milliseconds(200))
        job.cancel()

        let failure = await job.value as? SystemCommandRunner.Failure
        #expect(failure == .cancelled("/bin/sleep"))
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test("A shell is never accepted as a relative path")
    func rejectsRelativePath() {
        #expect(throws: SystemCommandRunner.Failure.notAbsolutePath("sh")) {
            try SystemCommandRunner().run(executable: "sh", arguments: [], timeout: 1)
        }
    }
}
