import Foundation
import SimphonyModel

public enum ReportedTestStatus: String, Sendable, Hashable, Codable {
    case passed
    case failed
    case skipped
    case missingRuntime
    case executionError
}

public struct ReportedDestination: Sendable, Hashable, Codable {
    public let deviceName: String
    public let deviceUDID: String

    public init(deviceName: String, deviceUDID: String) {
        self.deviceName = deviceName
        self.deviceUDID = deviceUDID
    }
}

public struct TestExecutionRecord: Sendable, Hashable, Codable {
    public let identifier: String
    public let target: String
    public let suite: String
    public let requestedConstraints: [String]
    public let effectiveRuntime: OSVersion?
    public let missingConstraint: String?
    public let destination: ReportedDestination?
    public let status: ReportedTestStatus
    public let durationSeconds: Double
    public let diagnostics: [String]

    public init(
        identifier: String,
        target: String,
        suite: String,
        requestedConstraints: [String],
        effectiveRuntime: OSVersion?,
        missingConstraint: String? = nil,
        destination: ReportedDestination?,
        status: ReportedTestStatus,
        durationSeconds: Double,
        diagnostics: [String] = []
    ) {
        self.identifier = identifier
        self.target = target
        self.suite = suite
        self.requestedConstraints = requestedConstraints
        self.effectiveRuntime = effectiveRuntime
        self.missingConstraint = missingConstraint
        self.destination = destination
        self.status = status
        self.durationSeconds = durationSeconds
        self.diagnostics = diagnostics
    }
}

public struct RuntimeSummary: Sendable, Hashable, Codable {
    public let runtimeVersion: OSVersion
    public let runtimeName: String
    public let destination: ReportedDestination
    public let passed: Int
    public let failed: Int
    public let skipped: Int
    public let durationSeconds: Double
    public let logPath: String
    public let xcresultPath: String?

    public init(
        runtimeVersion: OSVersion,
        runtimeName: String,
        destination: ReportedDestination,
        passed: Int,
        failed: Int,
        skipped: Int,
        durationSeconds: Double,
        logPath: String,
        xcresultPath: String?
    ) {
        self.runtimeVersion = runtimeVersion
        self.runtimeName = runtimeName
        self.destination = destination
        self.passed = passed
        self.failed = failed
        self.skipped = skipped
        self.durationSeconds = durationSeconds
        self.logPath = logPath
        self.xcresultPath = xcresultPath
    }
}

public struct ReportTotals: Sendable, Hashable, Codable {
    public let total: Int
    public let passed: Int
    public let failed: Int
    public let skipped: Int
    public let missingRuntime: Int
    public let executionError: Int

    public init(
        total: Int,
        passed: Int,
        failed: Int,
        skipped: Int,
        missingRuntime: Int,
        executionError: Int
    ) {
        self.total = total
        self.passed = passed
        self.failed = failed
        self.skipped = skipped
        self.missingRuntime = missingRuntime
        self.executionError = executionError
    }
}

public struct SimphonyReport: Sendable, Hashable, Codable {
    public let schemaVersion: Int
    public let validationMode: DiscoveryValidationMode
    public let scheme: String
    public let buildConfiguration: String
    public let exitCode: Int32
    public let totalDurationSeconds: Double
    public let totals: ReportTotals
    public let runtimes: [RuntimeSummary]
    public let tests: [TestExecutionRecord]
    public let missingRequirements: [MissingRuntimeRequirement]
    public let combinedXCResultPath: String?
    public let coverage: CoverageSummary?
    public let warnings: [String]
    public let errors: [String]

    public init(
        schemaVersion: Int = 1,
        validationMode: DiscoveryValidationMode,
        scheme: String,
        buildConfiguration: String,
        exitCode: SimphonyExitCode,
        totalDurationSeconds: Double,
        runtimes: [RuntimeSummary],
        tests: [TestExecutionRecord],
        missingRequirements: [MissingRuntimeRequirement],
        combinedXCResultPath: String? = nil,
        coverage: CoverageSummary? = nil,
        warnings: [String] = [],
        errors: [String]
    ) {
        self.schemaVersion = schemaVersion
        self.validationMode = validationMode
        self.scheme = scheme
        self.buildConfiguration = buildConfiguration
        self.exitCode = exitCode.rawValue
        self.totalDurationSeconds = totalDurationSeconds
        self.runtimes = runtimes
        self.tests = tests
        self.missingRequirements = missingRequirements
        self.combinedXCResultPath = combinedXCResultPath
        self.coverage = coverage
        self.warnings = warnings
        self.errors = errors

        totals = ReportTotals(
            total: tests.count,
            passed: tests.filter { $0.status == .passed }.count,
            failed: tests.filter { $0.status == .failed }.count,
            skipped: tests.filter { $0.status == .skipped }.count,
            missingRuntime: tests.filter { $0.status == .missingRuntime }.count,
            executionError: tests.filter { $0.status == .executionError }.count
        )
    }

    public func encodePrettyJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
