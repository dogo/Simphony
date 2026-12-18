import SimphonyModel

public struct ResolvedStaticTest: Sendable, Hashable {
    public let targetName: String
    public let suitePath: [String]
    public let functionSignature: String
    public let canonicalIdentifier: String
    public let isParameterized: Bool
    public let effectiveConstraint: RuntimeConstraint?
    public let location: SourcePosition

    public init(
        targetName: String,
        suitePath: [String],
        functionSignature: String,
        canonicalIdentifier: String,
        isParameterized: Bool,
        effectiveConstraint: RuntimeConstraint?,
        location: SourcePosition
    ) {
        self.targetName = targetName
        self.suitePath = suitePath
        self.functionSignature = functionSignature
        self.canonicalIdentifier = canonicalIdentifier
        self.isParameterized = isParameterized
        self.effectiveConstraint = effectiveConstraint
        self.location = location
    }
}

public struct TraitResolutionResult: Sendable, Hashable {
    public let tests: [ResolvedStaticTest]
    public let diagnostics: [DiscoveryDiagnostic]
    public let nonSwiftTestingClassScopes: Set<String>

    public init(
        tests: [ResolvedStaticTest],
        diagnostics: [DiscoveryDiagnostic],
        nonSwiftTestingClassScopes: Set<String> = []
    ) {
        self.tests = tests
        self.diagnostics = diagnostics
        self.nonSwiftTestingClassScopes = nonSwiftTestingClassScopes
    }
}

public struct TraitResolver: Sendable {
    public init() {}

    public func resolve(from scanResult: ScanResult) -> TraitResolutionResult {
        var diagnostics = scanResult.diagnostics

        struct SuiteKey: Hashable {
            let targetName: String
            let suitePath: [String]
        }

        var suiteConstraintsByKey: [SuiteKey: [RuntimeConstraint]] = [:]
        for suite in scanResult.suites where !suite.constraints.isEmpty {
            let key = SuiteKey(targetName: suite.targetName, suitePath: suite.suitePath)
            suiteConstraintsByKey[key, default: []].append(contentsOf: suite.constraints)
        }

        var resolvedTests: [ResolvedStaticTest] = []

        for test in scanResult.tests {
            var inheritedConstraints: [RuntimeConstraint] = []

            if !test.suitePath.isEmpty {
                for depth in 1 ... test.suitePath.count {
                    let prefix = Array(test.suitePath.prefix(depth))
                    let key = SuiteKey(targetName: test.targetName, suitePath: prefix)
                    if let constraints = suiteConstraintsByKey[key] {
                        inheritedConstraints.append(contentsOf: constraints)
                    }
                }
            }

            let allConstraints = inheritedConstraints + test.constraints

            let effectiveConstraint: RuntimeConstraint?
            if allConstraints.isEmpty {
                effectiveConstraint = nil
            } else if let intersected = RuntimeConstraint.intersect(allConstraints) {
                if intersected.isEmpty, !test.hasInvalidRuntimeTrait {
                    let chainDescription = allConstraints
                        .map { "[\($0.description)]" }
                        .joined(separator: " AND ")
                    diagnostics.append(
                        DiscoveryDiagnostic(
                            severity: .error,
                            code: .emptyRuntimeIntersection,
                            message: "Test '\(test.canonicalIdentifier)' has an empty runtime intersection: \(chainDescription).",
                            location: test.location,
                            scopeIdentifier: test.canonicalIdentifier
                        )
                    )
                }
                effectiveConstraint = intersected
            } else {
                effectiveConstraint = nil
            }

            resolvedTests.append(
                ResolvedStaticTest(
                    targetName: test.targetName,
                    suitePath: test.suitePath,
                    functionSignature: test.functionSignature,
                    canonicalIdentifier: test.canonicalIdentifier,
                    isParameterized: test.isParameterized,
                    effectiveConstraint: effectiveConstraint,
                    location: test.location
                )
            )
        }

        var swiftTestingDirectScopes: Set<String> = []
        for suite in scanResult.suites where !suite.suitePath.isEmpty {
            swiftTestingDirectScopes.insert("\(suite.targetName)/\(suite.suitePath.joined(separator: "/"))")
        }
        for test in scanResult.tests where !test.suitePath.isEmpty {
            swiftTestingDirectScopes.insert("\(test.targetName)/\(test.suitePath.joined(separator: "/"))")
        }

        var nonSwiftTestingClassScopes: Set<String> = []
        for inheritedClass in scanResult.inheritedClasses where !inheritedClass.typePath.isEmpty {
            let swiftScope = "\(inheritedClass.targetName)/\(inheritedClass.typePath.joined(separator: "/"))"
            guard !swiftTestingDirectScopes.contains(swiftScope) else {
                continue
            }
            nonSwiftTestingClassScopes.insert(swiftScope)
            if let objcName = inheritedClass.objcName, !objcName.isEmpty {
                nonSwiftTestingClassScopes.insert("\(inheritedClass.targetName)/\(objcName)")
            }
        }

        return TraitResolutionResult(
            tests: resolvedTests,
            diagnostics: diagnostics,
            nonSwiftTestingClassScopes: nonSwiftTestingClassScopes
        )
    }
}
