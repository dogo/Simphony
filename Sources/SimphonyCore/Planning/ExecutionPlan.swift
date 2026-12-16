import Foundation
import SimphonyModel

public struct ExecutionGroup: Sendable, Hashable, Codable {
    public let runtimeVersion: OSVersion
    public let runtimeIdentifier: String
    public let runtimeName: String
    public let deviceName: String
    public let deviceUDID: String
    public let testIdentifiers: [String]

    public init(
        runtimeVersion: OSVersion,
        runtimeIdentifier: String,
        runtimeName: String,
        deviceName: String,
        deviceUDID: String,
        testIdentifiers: [String]
    ) {
        self.runtimeVersion = runtimeVersion
        self.runtimeIdentifier = runtimeIdentifier
        self.runtimeName = runtimeName
        self.deviceName = deviceName
        self.deviceUDID = deviceUDID
        self.testIdentifiers = testIdentifiers
    }
}

public enum PlannedTestStatus: String, Sendable, Hashable, Codable {
    case scheduled
    case partiallyScheduled
    case missingRuntime
    case filteredOut
}

public struct MissingRuntimeRequirement: Sendable, Hashable, Codable {
    public let requestedConstraint: String
    public let testIdentifiers: [String]

    public init(requestedConstraint: String, testIdentifiers: [String]) {
        self.requestedConstraint = requestedConstraint
        self.testIdentifiers = testIdentifiers
    }
}

public struct PlannedTestEntry: Sendable, Hashable, Codable {
    public let identifier: String
    public let targetName: String
    public let suitePath: [String]
    public let isUnconstrained: Bool
    public let requestedConstraints: [String]
    public let scheduledRuntimes: [OSVersion]
    public let missingConstraints: [String]
    public let filteredOutConstraints: [String]
    public let status: PlannedTestStatus

    public init(
        identifier: String,
        targetName: String,
        suitePath: [String],
        isUnconstrained: Bool,
        requestedConstraints: [String],
        scheduledRuntimes: [OSVersion],
        missingConstraints: [String],
        filteredOutConstraints: [String],
        status: PlannedTestStatus
    ) {
        self.identifier = identifier
        self.targetName = targetName
        self.suitePath = suitePath
        self.isUnconstrained = isUnconstrained
        self.requestedConstraints = requestedConstraints
        self.scheduledRuntimes = scheduledRuntimes
        self.missingConstraints = missingConstraints
        self.filteredOutConstraints = filteredOutConstraints
        self.status = status
    }
}

public struct ExecutionPlan: Sendable, Hashable, Codable {
    public let schemaVersion: Int
    public let validationMode: DiscoveryValidationMode
    public let scheme: String
    public let buildConfiguration: String
    public let defaultRuntimeDescription: String?
    public let missingRuntimePolicy: MissingRuntimePolicy
    public let groups: [ExecutionGroup]
    public let entries: [PlannedTestEntry]
    public let missingRequirements: [MissingRuntimeRequirement]
    public let diagnostics: [DiscoveryDiagnostic]

    public init(
        schemaVersion: Int = 1,
        validationMode: DiscoveryValidationMode,
        scheme: String,
        buildConfiguration: String,
        defaultRuntimeDescription: String?,
        missingRuntimePolicy: MissingRuntimePolicy,
        groups: [ExecutionGroup],
        entries: [PlannedTestEntry],
        missingRequirements: [MissingRuntimeRequirement],
        diagnostics: [DiscoveryDiagnostic]
    ) {
        self.schemaVersion = schemaVersion
        self.validationMode = validationMode
        self.scheme = scheme
        self.buildConfiguration = buildConfiguration
        self.defaultRuntimeDescription = defaultRuntimeDescription
        self.missingRuntimePolicy = missingRuntimePolicy
        self.groups = groups
        self.entries = entries
        self.missingRequirements = missingRequirements
        self.diagnostics = diagnostics
    }

    public var hasDiscoveryErrors: Bool {
        diagnostics.contains { $0.severity == .error }
    }

    public var hasMissingRuntimes: Bool {
        !missingRequirements.isEmpty
    }

    public var plannedExitCode: SimphonyExitCode {
        var observed: [SimphonyExitCode] = []
        if hasDiscoveryErrors {
            observed.append(.discoveryFailure)
        }
        if hasMissingRuntimes {
            switch missingRuntimePolicy {
            case .fail:
                observed.append(.runtimeUnavailable)
            case .skip:
                observed.append(.incompleteCoverage)
            }
        }
        return SimphonyExitCode.resolve(observed)
    }

    public func encodePrettyJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
