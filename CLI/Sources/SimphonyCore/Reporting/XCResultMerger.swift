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
    case decodingFailed(String)
    case copyFailed(String)

    public var description: String {
        switch self {
        case let .toolFailed(reason):
            "xcresulttool failed: \(reason)"
        case let .decodingFailed(reason):
            "Failed to decode xcresulttool output: \(reason)"
        case let .copyFailed(reason):
            "Failed to copy single xcresult bundle: \(reason)"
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

    /// Merges one or more `.xcresult` bundles into `outputPath`.
    /// - Returns: `outputPath` if at least one bundle was consolidated, or `nil` when `xcresultPaths` is empty.
    public func merge(
        xcresultPaths: [String],
        outputPath: String
    ) async throws -> String? {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: outputPath) {
            try fileManager.removeItem(atPath: outputPath)
        }

        guard !xcresultPaths.isEmpty else {
            return nil
        }

        let parentURL = URL(fileURLWithPath: outputPath).deletingLastPathComponent()
        try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)

        if xcresultPaths.count == 1, let singlePath = xcresultPaths.first {
            do {
                try fileManager.copyItem(atPath: singlePath, toPath: outputPath)
                return outputPath
            } catch {
                throw XCResultMergeError.copyFailed(error.localizedDescription)
            }
        }

        let args = XcodebuildCommandBuilder.xcresultMergeArguments(
            inputPaths: xcresultPaths,
            outputPath: outputPath
        )
        let output = try await processRunner.run(executable: xcrunPath, arguments: args)
        guard output.exitCode == 0 else {
            let reason = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw XCResultMergeError.toolFailed(reason.isEmpty ? fallback : reason)
        }
        return outputPath
    }

    public func contentAvailability(xcresultPath: String) async throws -> XCResultContentAvailability {
        let args = XcodebuildCommandBuilder.xcresultContentAvailabilityArguments(xcresultPath: xcresultPath)
        let output = try await processRunner.run(executable: xcrunPath, arguments: args)
        guard output.exitCode == 0 else {
            let reason = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw XCResultMergeError.toolFailed(reason.isEmpty ? fallback : reason)
        }
        do {
            return try JSONDecoder().decode(XCResultContentAvailability.self, from: output.stdout)
        } catch {
            throw XCResultMergeError.decodingFailed(error.localizedDescription)
        }
    }
}
