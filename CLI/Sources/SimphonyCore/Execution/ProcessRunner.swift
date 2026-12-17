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
            var cancelled = false
            var terminated = false
        }

        private let lock = OSAllocatedUnfairLock(initialState: State())

        func register(_ process: Process) -> Bool {
            lock.withLock { state in
                if state.cancelled {
                    return false
                }
                state.process = process
                return true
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
                guard !state.terminated else { return nil }
                return state.process
            }
            guard let process = processToTerminate, process.isRunning else { return }
            let pid = process.processIdentifier
            process.terminate()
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

                stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if !data.isEmpty {
                        stdoutBuffer.withLock { $0.append(data) }
                    }
                }

                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if !data.isEmpty {
                        stderrBuffer.withLock { $0.append(data) }
                    }
                }

                process.terminationHandler = { finishedProcess in
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil

                    let remainingOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    let remainingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()

                    let finalOut = stdoutBuffer.withLock { state -> Data in
                        state.append(remainingOut)
                        return state
                    }
                    let finalErr = stderrBuffer.withLock { state -> Data in
                        state.append(remainingErr)
                        return state
                    }

                    let wasCancelled = lifecycle.markTerminated()
                    if wasCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(
                            returning: ProcessOutput(
                                exitCode: finishedProcess.terminationStatus,
                                stdout: finalOut,
                                stderr: finalErr
                            )
                        )
                    }
                }

                guard lifecycle.register(process) else {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: CancellationError())
                    return
                }

                do {
                    try process.run()
                } catch {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    _ = lifecycle.markTerminated()
                    continuation.resume(
                        throwing: ProcessRunnerError.failedToLaunch(
                            executable: executable,
                            reason: error.localizedDescription
                        )
                    )
                }
            }
        } onCancel: {
            lifecycle.cancel()
        }
    }
}
