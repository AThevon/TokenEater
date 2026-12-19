import Foundation

/// Answers runs from a script, so no test ever spawns a process.
final class MockProcessRunner: ProcessRunnerProtocol, @unchecked Sendable {
    struct Call: Equatable {
        let executable: URL
        let arguments: [String]
        let environment: [String: String]
        let timeout: TimeInterval
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    /// What every run answers, unless `answers` still holds one.
    var result: Result<ProcessOutput, ProcessRunFailure> = .success(ProcessOutput(exitCode: 0, stdout: Data()))
    /// Answers taken in order, one per run, before `result`.
    var answers: [Result<ProcessOutput, ProcessRunFailure>] = []

    var calls: [Call] {
        lock.lock(); defer { lock.unlock() }
        return _calls
    }

    func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async throws -> ProcessOutput {
        lock.lock()
        _calls.append(Call(executable: executable, arguments: arguments, environment: environment, timeout: timeout))
        let answer = answers.isEmpty ? result : answers.removeFirst()
        lock.unlock()
        return try answer.get()
    }

    static func printing(_ json: String, exitCode: Int32 = 0) -> Result<ProcessOutput, ProcessRunFailure> {
        .success(ProcessOutput(exitCode: exitCode, stdout: Data(json.utf8)))
    }

    static func failing(_ stderr: String, exitCode: Int32 = 1) -> Result<ProcessOutput, ProcessRunFailure> {
        .success(ProcessOutput(exitCode: exitCode, stdout: Data(), stderr: Data(stderr.utf8)))
    }
}
