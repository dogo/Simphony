import Foundation
import SimphonyModel

public struct LineCoverage: Sendable, Hashable, Codable {
    public let line: Int
    public let isExecutable: Bool
    public let executionCount: Int

    public init(line: Int, isExecutable: Bool, executionCount: Int = 0) {
        self.line = line
        self.isExecutable = isExecutable
        self.executionCount = executionCount
    }
}

public struct FileCoverage: Sendable, Hashable, Codable {
    public let path: String
    public let name: String
    public let targets: [String]
    public let coveredLines: Int
    public let executableLines: Int
    public let lineCoverage: Double
    public let lines: [LineCoverage]

    public init(
        path: String,
        name: String? = nil,
        targets: [String] = [],
        lines: [LineCoverage]
    ) {
        self.path = path
        self.name = name ?? URL(fileURLWithPath: path).lastPathComponent
        self.targets = targets.sorted()
        let sortedLines = lines.sorted { $0.line < $1.line }
        self.lines = sortedLines
        let executable = sortedLines.filter(\.isExecutable)
        executableLines = executable.count
        coveredLines = executable.filter { $0.executionCount > 0 }.count
        lineCoverage = executableLines > 0 ? Double(coveredLines) / Double(executableLines) : 0
    }
}

public struct TargetCoverage: Sendable, Hashable, Codable {
    public let name: String
    public let coveredLines: Int
    public let executableLines: Int
    public let lineCoverage: Double
    public let files: [String]

    public init(
        name: String,
        coveredLines: Int,
        executableLines: Int,
        files: [String]
    ) {
        self.name = name
        self.coveredLines = coveredLines
        self.executableLines = executableLines
        lineCoverage = executableLines > 0 ? Double(coveredLines) / Double(executableLines) : 0
        self.files = files.sorted()
    }
}

public struct RuntimeCoverageReport: Sendable, Hashable, Codable {
    public let schemaVersion: Int
    public let runtimeVersion: OSVersion
    public let runtimeName: String
    public let coveredLines: Int
    public let executableLines: Int
    public let lineCoverage: Double
    public let targets: [TargetCoverage]
    public let files: [FileCoverage]

    public init(
        schemaVersion: Int = 1,
        runtimeVersion: OSVersion,
        runtimeName: String,
        targets: [TargetCoverage],
        files: [FileCoverage]
    ) {
        self.schemaVersion = schemaVersion
        self.runtimeVersion = runtimeVersion
        self.runtimeName = runtimeName
        self.targets = targets.sorted { $0.name < $1.name }
        let sortedFiles = files.sorted { $0.path < $1.path }
        self.files = sortedFiles
        coveredLines = sortedFiles.reduce(0) { $0 + $1.coveredLines }
        executableLines = sortedFiles.reduce(0) { $0 + $1.executableLines }
        lineCoverage = executableLines > 0 ? Double(coveredLines) / Double(executableLines) : 0
    }

    public func encodePrettyJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

public struct RuntimeCoverageSummary: Sendable, Hashable, Codable {
    public let runtimeVersion: OSVersion
    public let runtimeName: String
    public let hasCoverage: Bool
    public let coveredLines: Int
    public let executableLines: Int
    public let lineCoverage: Double
    public let reportPath: String?

    public init(
        runtimeVersion: OSVersion,
        runtimeName: String,
        hasCoverage: Bool,
        coveredLines: Int,
        executableLines: Int,
        reportPath: String?
    ) {
        self.runtimeVersion = runtimeVersion
        self.runtimeName = runtimeName
        self.hasCoverage = hasCoverage
        self.coveredLines = coveredLines
        self.executableLines = executableLines
        lineCoverage = executableLines > 0 ? Double(coveredLines) / Double(executableLines) : 0
        self.reportPath = reportPath
    }
}

public struct CombinedCoverageReport: Sendable, Hashable, Codable {
    public let schemaVersion: Int
    public let isPartial: Bool
    public let missingRuntimes: [String]
    public let coveredLines: Int
    public let executableLines: Int
    public let lineCoverage: Double
    public let runtimes: [RuntimeCoverageSummary]
    public let targets: [TargetCoverage]
    public let files: [FileCoverage]

    public init(
        schemaVersion: Int = 1,
        isPartial: Bool,
        missingRuntimes: [String],
        runtimes: [RuntimeCoverageSummary],
        targets: [TargetCoverage],
        files: [FileCoverage]
    ) {
        self.schemaVersion = schemaVersion
        self.isPartial = isPartial
        self.missingRuntimes = missingRuntimes
        self.runtimes = runtimes
        self.targets = targets.sorted { $0.name < $1.name }
        let sortedFiles = files.sorted { $0.path < $1.path }
        self.files = sortedFiles
        coveredLines = sortedFiles.reduce(0) { $0 + $1.coveredLines }
        executableLines = sortedFiles.reduce(0) { $0 + $1.executableLines }
        lineCoverage = executableLines > 0 ? Double(coveredLines) / Double(executableLines) : 0
    }

    public func encodePrettyJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public func makeSummary(
        combinedJSONPath: String?,
        coberturaXMLPath: String?
    ) -> CoverageSummary {
        CoverageSummary(
            isPartial: isPartial,
            missingRuntimes: missingRuntimes,
            coveredLines: coveredLines,
            executableLines: executableLines,
            combinedJSONPath: combinedJSONPath,
            coberturaXMLPath: coberturaXMLPath,
            runtimes: runtimes
        )
    }
}

public struct CoverageSummary: Sendable, Hashable, Codable {
    public let isPartial: Bool
    public let missingRuntimes: [String]
    public let coveredLines: Int
    public let executableLines: Int
    public let lineCoverage: Double
    public let combinedJSONPath: String?
    public let coberturaXMLPath: String?
    public let runtimes: [RuntimeCoverageSummary]

    public init(
        isPartial: Bool,
        missingRuntimes: [String],
        coveredLines: Int,
        executableLines: Int,
        combinedJSONPath: String?,
        coberturaXMLPath: String?,
        runtimes: [RuntimeCoverageSummary]
    ) {
        self.isPartial = isPartial
        self.missingRuntimes = missingRuntimes
        self.coveredLines = coveredLines
        self.executableLines = executableLines
        lineCoverage = executableLines > 0 ? Double(coveredLines) / Double(executableLines) : 0
        self.combinedJSONPath = combinedJSONPath
        self.coberturaXMLPath = coberturaXMLPath
        self.runtimes = runtimes
    }
}
