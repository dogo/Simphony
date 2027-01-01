import Foundation

public enum DiagnosticSeverity: String, Sendable, Hashable, Codable {
    case warning
    case error
}

public struct SourcePosition: Sendable, Hashable, Codable, CustomStringConvertible {
    public let filePath: String
    public let line: Int
    public let column: Int

    public init(filePath: String, line: Int, column: Int) {
        self.filePath = filePath
        self.line = line
        self.column = column
    }

    public var description: String {
        "\(filePath):\(line):\(column)"
    }
}

public enum DiscoveryDiagnosticCode: String, Sendable, Hashable, Codable {
    case dynamicRuntimeExpression
    case indirectRuntimeTrait
    case invalidRuntimeArgument
    case emptyRuntimeIntersection
    case unresolvedSourceFile
    case missingTestTarget
    case missingScheme
    case unsupportedTestPlan
    case ambiguousTestIdentifier
    case uncorrelatedStaticTest
    case uncorrelatedInventoryTest
    case inventoryEnumerationError
}

public struct DiscoveryDiagnostic: Sendable, Hashable, Codable, CustomStringConvertible {
    public let severity: DiagnosticSeverity
    public let code: DiscoveryDiagnosticCode
    public let message: String
    public let location: SourcePosition?
    public let scopeIdentifier: String?

    public init(
        severity: DiagnosticSeverity,
        code: DiscoveryDiagnosticCode,
        message: String,
        location: SourcePosition? = nil,
        scopeIdentifier: String? = nil
    ) {
        self.severity = severity
        self.code = code
        self.message = message
        self.location = location
        self.scopeIdentifier = scopeIdentifier
    }

    public var description: String {
        if let location {
            return "[\(severity.rawValue):\(code.rawValue)] \(location): \(message)"
        }
        return "[\(severity.rawValue):\(code.rawValue)] \(message)"
    }
}

public enum DiscoveryError: Error, Sendable, Equatable, CustomStringConvertible {
    case containerNotFound(String)
    case packageInspectionFailed(path: String, reason: String)
    case schemeNotFound(scheme: String, searchedPaths: [String])
    case noTestTargetsFound(scheme: String)
    case inventoryContainsErrors([String])
    case invalidInventoryJSON(String)
    case unresolvedDiagnostics([DiscoveryDiagnostic])

    public var description: String {
        switch self {
        case let .containerNotFound(path):
            "Project, workspace, or Swift package not found at '\(path)'."
        case let .packageInspectionFailed(path, reason):
            "Failed to inspect Swift package at '\(path)': \(reason)"
        case let .schemeNotFound(scheme, searched):
            "Scheme '\(scheme)' not found. Searched: \(searched.joined(separator: ", "))."
        case let .noTestTargetsFound(scheme):
            "No enabled test targets found in scheme '\(scheme)'."
        case let .inventoryContainsErrors(errors):
            "Xcode test enumeration reported errors: \(errors.joined(separator: "; "))."
        case let .invalidInventoryJSON(details):
            "Failed to decode Xcode test enumeration JSON: \(details)."
        case let .unresolvedDiagnostics(diagnostics):
            diagnostics.map(\.description).joined(separator: "\n")
        }
    }
}
