import Foundation

/// Runs a CLI headless (see `ProcessRunnerProtocol`).
///
/// A GUI app has no shell around it, so the command gets exactly what it is
/// given: stdin is `/dev/null` (a prompt reads end of file and gives up
/// instead of waiting), the working folder is a fresh private one, and that
/// folder holds an `open` and an `xdg-open` that do nothing, first on the
/// `PATH` and named by `BROWSER`, so a signed-out tool cannot start a
/// browser login on a timer. Output past 1 MiB stops the run. The folder is
/// deleted afterwards.
final class ProcessRunner: ProcessRunnerProtocol, @unchecked Sendable {
    static let outputLimit = 1 << 20

    func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async throws -> ProcessOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    try Self.runBlocking(executable, arguments: arguments, environment: environment, timeout: timeout)
                })
            }
        }
    }

    // MARK: - Private

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var data = Data()
        private(set) var overflowed = false

        /// False once the limit is crossed.
        func append(_ chunk: Data) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard !overflowed else { return false }
            if data.count + chunk.count > ProcessRunner.outputLimit {
                overflowed = true
                return false
            }
            data.append(chunk)
            return true
        }

        var snapshot: (Data, Bool) {
            lock.lock(); defer { lock.unlock() }
            return (data, overflowed)
        }
    }

    private static func runBlocking(
        _ executable: URL,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) throws -> ProcessOutput {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokeneater-run-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw ProcessRunFailure.launchFailed
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["open", "xdg-open"] {
            FileManager.default.createFile(
                atPath: folder.appendingPathComponent(name).path,
                contents: Data("#!/bin/sh\nexit 1\n".utf8),
                attributes: [.posixPermissions: 0o700]
            )
        }

        var environment = environment
        environment["PATH"] = folder.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        environment["BROWSER"] = folder.appendingPathComponent("open").path

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = folder
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }

        let stdout = Collected()
        let stderr = Collected()
        let readers = DispatchGroup()
        for (pipe, sink) in [(out, stdout), (err, stderr)] {
            readers.enter()
            DispatchQueue.global(qos: .utility).async {
                let handle = pipe.fileHandleForReading
                while let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty {
                    if !sink.append(chunk), process.isRunning { process.terminate() }
                }
                readers.leave()
            }
        }

        do {
            try process.run()
        } catch {
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForWriting.close()
            throw ProcessRunFailure.launchFailed
        }
        // The child holds its own copies; ours would keep the readers from
        // ever seeing the end of the output.
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()

        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 2)
            }
            _ = readers.wait(timeout: .now() + 1)
            throw ProcessRunFailure.timedOut
        }
        // A descendant that kept the pipes open must not hold the run.
        _ = readers.wait(timeout: .now() + 2)

        let (outData, outOverflow) = stdout.snapshot
        let (errData, errOverflow) = stderr.snapshot
        if outOverflow || errOverflow { throw ProcessRunFailure.outputTooLarge }
        return ProcessOutput(exitCode: process.terminationStatus, stdout: outData, stderr: errData)
    }
}
