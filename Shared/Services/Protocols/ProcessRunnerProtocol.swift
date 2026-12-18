import Foundation

/// Runs a command-line tool once, headless, and hands back what it printed.
/// The seam between a usage source that asks a CLI (`agy usage --json`) and
/// the process itself, so the tests never spawn one (`MockProcessRunner`).
protocol ProcessRunnerProtocol: Sendable {
    /// Runs `executable` off the main thread with stdin closed, in a private
    /// working folder where it cannot open a browser, and waits at most
    /// `timeout`. Throws `ProcessRunFailure` when it could not start, ran
    /// too long or printed too much; a non-zero exit is an output, not an
    /// error.
    func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async throws -> ProcessOutput
}

/// What a finished command printed.
struct ProcessOutput: Equatable, Sendable {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data

    init(exitCode: Int32, stdout: Data, stderr: Data = Data()) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

enum ProcessRunFailure: Error, Equatable, Sendable {
    case launchFailed
    case timedOut
    case outputTooLarge
}
