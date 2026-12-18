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

        let swiftTestingScopePrefixes = buildSwiftTestingScopePrefixes(from: staticResult.tests)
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
                let isKnownNonSwiftTesting = isKnownNonSwiftTestingClassMember(
                    identifier,
                    nonSwiftTestingClassScopes: staticResult.nonSwiftTestingClassScopes,
                    swiftTestingScopePrefixes: swiftTestingScopePrefixes
                )
                if isSwiftTestingIdentifier(identifier), !isKnownNonSwiftTesting {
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
                            message: "Skipping non-Swift-Testing inventory entry '\(identifier)' (XCTest is not managed by Simphony).",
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

    private func buildSwiftTestingScopePrefixes(from tests: [ResolvedStaticTest]) -> Set<String> {
        var prefixes: Set<String> = []
        for test in tests where !test.suitePath.isEmpty {
            for depth in 1 ... test.suitePath.count {
                let path = test.suitePath.prefix(depth).joined(separator: "/")
                prefixes.insert("\(test.targetName)/\(path)")
            }
        }
        return prefixes
    }

    private func isKnownNonSwiftTestingClassMember(
        _ identifier: String,
        nonSwiftTestingClassScopes: Set<String>,
        swiftTestingScopePrefixes: Set<String>
    ) -> Bool {
        guard !nonSwiftTestingClassScopes.isEmpty else {
            return false
        }
        let components = identifier.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count >= 3 else {
            return false
        }

        let directParentScope = components.dropLast().joined(separator: "/")
        if nonSwiftTestingClassScopes.contains(directParentScope) {
            return true
        }

        if components.count >= 4 {
            for endIndex in 1 ..< (components.count - 2) {
                let ancestorScope = components[0 ... endIndex].joined(separator: "/")
                if nonSwiftTestingClassScopes.contains(ancestorScope),
                   !swiftTestingScopePrefixes.contains(ancestorScope) {
                    return true
                }
            }
        }

        return false
    }

    private func isSwiftTestingIdentifier(_ identifier: String) -> Bool {
        let components = identifier.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count >= 2,
              let target = components.first,
              !target.isEmpty,
              let lastComponent = components.last
        else {
            return false
        }

        if components.count > 2 {
            for suiteComponent in components[1 ..< (components.count - 1)] {
                guard isValidSwiftTypePathComponent(suiteComponent) else {
                    return false
                }
            }
        }

        return isValidSwiftTestingFunctionSignature(lastComponent)
    }

    private func isValidSwiftTypePathComponent(_ component: Substring) -> Bool {
        guard !component.isEmpty else {
            return false
        }
        return component
            .split(separator: ".", omittingEmptySubsequences: false)
            .allSatisfy(isValidSwiftIdentifier)
    }

    private func isValidSwiftTestingFunctionSignature(_ signature: Substring) -> Bool {
        guard signature.hasSuffix(")"),
              let openParen = signature.firstIndex(of: "(")
        else {
            return false
        }

        let baseName = signature[..<openParen]
        guard isValidSwiftIdentifier(baseName) else {
            return false
        }

        let paramsStart = signature.index(after: openParen)
        let paramsEnd = signature.index(before: signature.endIndex)
        let params = signature[paramsStart ..< paramsEnd]

        if params.isEmpty {
            return true
        }

        guard params.hasSuffix(":") else {
            return false
        }

        let labels = params.dropLast().split(separator: ":", omittingEmptySubsequences: false)
        guard !labels.isEmpty else {
            return false
        }
        return labels.allSatisfy { label in
            label == "_" || isValidSwiftIdentifier(label)
        }
    }

    private func isValidSwiftIdentifier(_ raw: Substring) -> Bool {
        let text: Substring = if raw.count >= 2, raw.hasPrefix("`"), raw.hasSuffix("`") {
            raw.dropFirst().dropLast()
        } else {
            raw
        }
        guard let first = text.unicodeScalars.first else {
            return false
        }
        guard first == "_" || first.properties.isXIDStart else {
            return false
        }
        return text.unicodeScalars.dropFirst().allSatisfy { scalar in
            scalar == "_" || scalar.properties.isXIDContinue
        }
    }
}
