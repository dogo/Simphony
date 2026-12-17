import Foundation

public struct XCResultContentAvailability: Sendable, Hashable, Codable {
    public let hasCoverage: Bool
    public let hasTestResults: Bool
    public let hasDiagnostics: Bool

    public init(
        hasCoverage: Bool,
        hasTestResults: Bool = true,
        hasDiagnostics: Bool = false
    ) {
        self.hasCoverage = hasCoverage
        self.hasTestResults = hasTestResults
        self.hasDiagnostics = hasDiagnostics
    }

    private enum CodingKeys: String, CodingKey {
        case hasCoverage
        case hasTestResults
        case hasDiagnostics
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hasCoverage = try container.decodeIfPresent(Bool.self, forKey: .hasCoverage) ?? false
        hasTestResults = try container.decodeIfPresent(Bool.self, forKey: .hasTestResults) ?? false
        hasDiagnostics = try container.decodeIfPresent(Bool.self, forKey: .hasDiagnostics) ?? false
    }
}

public enum XCResultMergeError: Error, Sendable, Equatable, CustomStringConvertible {
    case toolFailed(String)
    case unsupportedCommand(String)
    case decodingFailed(String)
    case copyFailed(String)
    case cleanupFailed(String)

    public var description: String {
        switch self {
        case let .toolFailed(reason):
            "xcresulttool failed: \(reason)"
        case let .unsupportedCommand(reason):
            "xcresulttool subcommand not supported by installed Xcode: \(reason)"
        case let .decodingFailed(reason):
            "Failed to decode xcresulttool output: \(reason)"
        case let .copyFailed(reason):
            "Failed to copy single xcresult bundle: \(reason)"
        case let .cleanupFailed(reason):
            "Failed to replace xcresult output path: \(reason)"
        }
    }
}

public struct XCResultMerger: Sendable {
    private let processRunner: any ProcessRunning
    private let xcrunPath: String

    public init(
        processRunner: any ProcessRunning = SystemProcessRunner(),
        xcrunPath: String = "/usr/bin/xcrun"
    ) {
        self.processRunner = processRunner
        self.xcrunPath = xcrunPath
    }

    /// Merges one or more `.xcresult` bundles into `outputPath` via a sibling staging directory
    /// so a failed or cancelled merge never leaves a partial `combined.xcresult` behind.
    /// - Returns: `outputPath` if at least one bundle was consolidated, or `nil` when `xcresultPaths` is empty.
    public func merge(
        xcresultPaths: [String],
        outputPath: String
    ) async throws -> String? {
        try Task.checkCancellation()
        let fileManager = FileManager.default

        guard !xcresultPaths.isEmpty else {
            try Self.removeItemIfPresent(atPath: outputPath)
            return nil
        }

        let outputURL = URL(fileURLWithPath: outputPath)
        let parentURL = outputURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)

        let stagingDir = parentURL.appendingPathComponent(".xcresult-merge-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: stagingDir) }

        let stagedBundleURL = stagingDir.appendingPathComponent(outputURL.lastPathComponent)

        if xcresultPaths.count == 1, let singlePath = xcresultPaths.first {
            do {
                try fileManager.copyItem(atPath: singlePath, toPath: stagedBundleURL.path)
            } catch {
                throw XCResultMergeError.copyFailed(error.localizedDescription)
            }
        } else {
            let args = XcodebuildCommandBuilder.xcresultMergeArguments(
                inputPaths: xcresultPaths,
                outputPath: stagedBundleURL.path
            )
            let output = try await processRunner.run(executable: xcrunPath, arguments: args)
            guard output.exitCode == 0 else {
                let reason = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                let fallback = output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
                throw XCResultMergeError.toolFailed(reason.isEmpty ? fallback : reason)
            }
            guard fileManager.fileExists(atPath: stagedBundleURL.path) else {
                throw XCResultMergeError.toolFailed("xcresulttool merge exited 0 without creating output bundle.")
            }
        }

        try Task.checkCancellation()
        try Self.removeItemIfPresent(atPath: outputPath)
        do {
            try fileManager.moveItem(at: stagedBundleURL, to: outputURL)
        } catch {
            throw XCResultMergeError.cleanupFailed(error.localizedDescription)
        }
        return outputPath
    }

    public func contentAvailability(xcresultPath: String) async throws -> XCResultContentAvailability {
        try Task.checkCancellation()
        let args = XcodebuildCommandBuilder.xcresultContentAvailabilityArguments(xcresultPath: xcresultPath)
        let output = try await processRunner.run(executable: xcrunPath, arguments: args)
        guard output.exitCode == 0 else {
            let stderr = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            let stdout = output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = stderr.isEmpty ? stdout : stderr
            if Self.isUnsupportedSubcommand(exitCode: output.exitCode, message: message) {
                throw XCResultMergeError.unsupportedCommand(message)
            }
            throw XCResultMergeError.toolFailed(message)
        }
        do {
            return try JSONDecoder().decode(XCResultContentAvailability.self, from: output.stdout)
        } catch {
            throw XCResultMergeError.decodingFailed(error.localizedDescription)
        }
    }

    private static func isUnsupportedSubcommand(exitCode: Int32, message: String) -> Bool {
        let lowered = message.lowercased()
        if lowered.contains("unexpected argument")
            || lowered.contains("unknown subcommand")
            || lowered.contains("unknown command")
            || lowered.contains("usage: xcresulttool get") {
            return true
        }
        return exitCode == 64 && lowered.contains("content-availability")
    }

    private static func removeItemIfPresent(atPath path: String) throws {
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return
        } catch {
            throw XCResultMergeError.cleanupFailed(error.localizedDescription)
        }
    }
}
