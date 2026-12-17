import SimphonyModel

public enum DiscoveryValidationMode: String, Sendable, Hashable, Codable {
    case validated
    case provisional
}

public struct DiscoveredTest: Sendable, Hashable {
    public let identifier: String
    public let targetName: String
    public let suitePath: [String]
    public let functionSignature: String
    public let isParameterized: Bool
    public let effectiveConstraint: RuntimeConstraint?
    public let location: SourcePosition?

    public init(
        identifier: String,
        targetName: String,
        suitePath: [String],
        functionSignature: String,
        isParameterized: Bool,
        effectiveConstraint: RuntimeConstraint?,
        location: SourcePosition?
    ) {
        self.identifier = identifier
        self.targetName = targetName
        self.suitePath = suitePath
        self.functionSignature = functionSignature
        self.isParameterized = isParameterized
        self.effectiveConstraint = effectiveConstraint
        self.location = location
    }
}

public struct DiscoveryReport: Sendable, Hashable {
    public let validationMode: DiscoveryValidationMode
    public let tests: [DiscoveredTest]
    public let diagnostics: [DiscoveryDiagnostic]

    public init(
        validationMode: DiscoveryValidationMode,
        tests: [DiscoveredTest],
        diagnostics: [DiscoveryDiagnostic]
    ) {
        self.validationMode = validationMode
        self.tests = tests
        self.diagnostics = diagnostics
    }

    public var hasErrors: Bool {
        diagnostics.contains { $0.severity == .error }
    }
}

public struct TestCorrelator: Sendable {
    public init() {}

    public func correlate(
        staticResult: TraitResolutionResult,
        inventory: XcodeTestInventory?,
        priorDiagnostics: [DiscoveryDiagnostic] = []
    ) -> DiscoveryReport {
        let groupedStatic = Dictionary(grouping: staticResult.tests, by: \.canonicalIdentifier)

        guard let inventory else {
            var diagnostics = priorDiagnostics + staticResult.diagnostics
            return buildProvisionalReport(
                groupedStatic: groupedStatic,
                diagnostics: &diagnostics
            )
        }

        let enabledIdentifiers = inventory.enabledIdentifiers
        let disabledSet = Set(inventory.disabledIdentifiers)
        let enabledSet = Set(enabledIdentifiers)

        // Retain global diagnostics and only static diagnostics that apply to enabled inventory tests.
        var diagnostics = priorDiagnostics + staticResult.diagnostics.filter { diagnostic in
            guard let scope = diagnostic.scopeIdentifier else {
                return true
            }
            return enabledIdentifiers.contains { id in
                id == scope || id.hasPrefix(scope + "/")
            }
        }

        var discoveredTests: [DiscoveredTest] = []

        for identifier in enabledIdentifiers {
            let matches = groupedStatic[identifier] ?? []
            switch matches.count {
            case 1:
                let match = matches[0]
                discoveredTests.append(
                    DiscoveredTest(
                        identifier: identifier,
                        targetName: match.targetName,
                        suitePath: match.suitePath,
                        functionSignature: match.functionSignature,
                        isParameterized: match.isParameterized,
                        effectiveConstraint: match.effectiveConstraint,
                        location: match.location
                    )
                )
            case 0:
                if isSwiftTestingIdentifier(identifier) {
                    diagnostics.append(
                        DiscoveryDiagnostic(
                            severity: .error,
                            code: .uncorrelatedInventoryTest,
                            message: "Xcode enumerated test '\(identifier)', but no matching Swift Testing declaration was discovered statically.",
                            scopeIdentifier: identifier
                        )
                    )
                } else {
                    diagnostics.append(
                        DiscoveryDiagnostic(
                            severity: .warning,
                            code: .uncorrelatedInventoryTest,
                            message: "Skipping non-Swift-Testing inventory entry '\(identifier)' (XCTest is not managed by Simphony in v0.1).",
                            scopeIdentifier: identifier
                        )
                    )
                }
            default:
                let locations = matches.map(\.location.description).joined(separator: ", ")
                diagnostics.append(
                    DiscoveryDiagnostic(
                        severity: .error,
                        code: .ambiguousTestIdentifier,
                        message: "Test identifier '\(identifier)' matches \(matches.count) static declarations (\(locations)).",
                        location: matches.first?.location,
                        scopeIdentifier: identifier
                    )
                )
            }
        }

        for (identifier, matches) in groupedStatic.sorted(by: { $0.key < $1.key }) {
            guard !enabledSet.contains(identifier), !disabledSet.contains(identifier) else {
                continue
            }
            for match in matches {
                diagnostics.append(
                    DiscoveryDiagnostic(
                        severity: .warning,
                        code: .uncorrelatedStaticTest,
                        message: "Static declaration '\(identifier)' was not present in the Xcode enumerated test inventory (possibly excluded by conditional compilation or test plan).",
                        location: match.location,
                        scopeIdentifier: identifier
                    )
                )
            }
        }

        return DiscoveryReport(
            validationMode: .validated,
            tests: discoveredTests.sorted { $0.identifier < $1.identifier },
            diagnostics: diagnostics
        )
    }

    private func buildProvisionalReport(
        groupedStatic: [String: [ResolvedStaticTest]],
        diagnostics: inout [DiscoveryDiagnostic]
    ) -> DiscoveryReport {
        var discoveredTests: [DiscoveredTest] = []

        for (identifier, matches) in groupedStatic.sorted(by: { $0.key < $1.key }) {
            if matches.count > 1 {
                let locations = matches.map(\.location.description).joined(separator: ", ")
                diagnostics.append(
                    DiscoveryDiagnostic(
                        severity: .error,
                        code: .ambiguousTestIdentifier,
                        message: "Test identifier '\(identifier)' matches \(matches.count) static declarations (\(locations)).",
                        location: matches.first?.location,
                        scopeIdentifier: identifier
                    )
                )
                continue
            }
            if let match = matches.first {
                discoveredTests.append(
                    DiscoveredTest(
                        identifier: identifier,
                        targetName: match.targetName,
                        suitePath: match.suitePath,
                        functionSignature: match.functionSignature,
                        isParameterized: match.isParameterized,
                        effectiveConstraint: match.effectiveConstraint,
                        location: match.location
                    )
                )
            }
        }

        return DiscoveryReport(
            validationMode: .provisional,
            tests: discoveredTests,
            diagnostics: diagnostics
        )
    }

    private func isSwiftTestingIdentifier(_ identifier: String) -> Bool {
        guard let lastComponent = identifier.split(separator: "/").last else {
            return false
        }
        return lastComponent.hasSuffix(")") && lastComponent.contains("(")
    }
}
