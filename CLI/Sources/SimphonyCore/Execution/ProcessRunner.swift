import Darwin
import Foundation
import os

public struct ProcessOutput: Sendable, Hashable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data, stderr: Data) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var stdoutString: String {
        // Lossy UTF-8 decoding is intentional for arbitrary subprocess stdout.
        // swiftlint:disable:next optional_data_string_conversion
        String(decoding: stdout, as: UTF8.self)
    }

    public var stderrString: String {
        // Lossy UTF-8 decoding is intentional for arbitrary subprocess stderr.
        // swiftlint:disable:next optional_data_string_conversion
        String(decoding: stderr, as: UTF8.self)
    }
}

public enum ProcessRunnerError: Error, Sendable, Equatable, CustomStringConvertible {
    case failedToLaunch(executable: String, reason: String)
    case nonZeroExit(executable: String, arguments: [String], exitCode: Int32, stderr: String)

    public var description: String {
        switch self {
        case let .failedToLaunch(executable, reason):
            return "Failed to launch '\(executable)': \(reason)"
        case let .nonZeroExit(executable, arguments, exitCode, stderr):
            let cmd = ([executable] + arguments).joined(separator: " ")
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.isEmpty {
                return "Command '\(cmd)' exited with code \(exitCode)."
            }
            return "Command '\(cmd)' exited with code \(exitCode): \(detail)"
        }
    }
}

public protocol ProcessRunning: Sendable {
    func run(
        executable: String,
        arguments: [String],
        environment: [String: String]?,
        currentDirectory: String?
    ) async throws -> ProcessOutput
}

public extension ProcessRunning {
    func run(
        executable: String,
        arguments: [String]
    ) async throws -> ProcessOutput {
        try await run(
            executable: executable,
            arguments: arguments,
            environment: nil,
            currentDirectory: nil
        )
    }
}

public struct SystemProcessRunner: ProcessRunning {
    public init() {}

    private final class ProcessLifecycleBox: @unchecked Sendable {
        struct State {
            var process: Process?
            var launched = false
            var cancelled = false
            var terminated = false
        }

        private let lock = OSAllocatedUnfairLock(initialState: State())

        func beginLaunch() -> Bool {
            lock.withLock { !$0.cancelled }
        }

        func didLaunch(_ process: Process) -> Bool {
            lock.withLock { state in
                state.process = process
                state.launched = true
                return state.cancelled
            }
        }

        func markTerminated() -> Bool {
            lock.withLock { state in
                state.terminated = true
                return state.cancelled
            }
        }

        func cancel() {
            let processToTerminate: Process? = lock.withLock { state in
                state.cancelled = true
                guard state.launched, !state.terminated else { return nil }
                return state.process
            }
            if let process = processToTerminate {
                terminateProcess(process)
            }
        }

        func terminateProcess(_ process: Process) {
            let pid = process.processIdentifier
            if process.isRunning {
                process.terminate()
            } else if pid > 0 {
                _ = kill(pid, SIGTERM)
            }
            // Schedule a SIGKILL fallback if the subprocess ignores SIGTERM.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
                let stillAlive = self.lock.withLock { !$0.terminated }
                if stillAlive, pid > 0 {
                    _ = kill(pid, SIGKILL)
                }
            }
        }
    }

    public func run(
        executable: String,
        arguments: [String],
        environment: [String: String]?,
        currentDirectory: String?
    ) async throws -> ProcessOutput {
        try Task.checkCancellation()

        let lifecycle = ProcessLifecycleBox()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments

                if let environment {
                    process.environment = environment
                }
                if let currentDirectory {
                    process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory)
                }

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let stdoutBuffer = OSAllocatedUnfairLock(initialState: Data())
                let stderrBuffer = OSAllocatedUnfairLock(initialState: Data())
                let ioGroup = DispatchGroup()

                guard lifecycle.beginLaunch() else {
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    continuation.resume(throwing: CancellationError())
                    return
                }

                // Enter IO group before launch so terminationHandler always waits for full pipe EOF drain.
                ioGroup.enter()
                ioGroup.enter()

                process.terminationHandler = { finishedProcess in
                    let wasCancelled = lifecycle.markTerminated()
                    ioGroup.notify(queue: .global(qos: .userInitiated)) {
                        try? stdoutPipe.fileHandleForReading.close()
                        try? stderrPipe.fileHandleForReading.close()

                        if wasCancelled {
                            continuation.resume(throwing: CancellationError())
                        } else {
                            let finalOut = stdoutBuffer.withLock { $0 }
                            let finalErr = stderrBuffer.withLock { $0 }
                            continuation.resume(
                                returning: ProcessOutput(
                                    exitCode: finishedProcess.terminationStatus,
                                    stdout: finalOut,
                                    stderr: finalErr
                                )
                            )
                        }
                    }
                }

                do {
                    try process.run()
                } catch {
                    ioGroup.leave()
                    ioGroup.leave()
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    _ = lifecycle.markTerminated()
                    continuation.resume(
                        throwing: ProcessRunnerError.failedToLaunch(
                            executable: executable,
                            reason: error.localizedDescription
                        )
                    )
                    return
                }

                DispatchQueue.global(qos: .userInitiated).async {
                    let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    stdoutBuffer.withLock { $0 = data }
                    ioGroup.leave()
                }

                DispatchQueue.global(qos: .userInitiated).async {
                    let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    stderrBuffer.withLock { $0 = data }
                    ioGroup.leave()
                }

                if lifecycle.didLaunch(process) {
                    lifecycle.terminateProcess(process)
                }
            }
        } onCancel: {
            lifecycle.cancel()
        }
    }
}
