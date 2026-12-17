import Foundation
import SimphonyCore
import SimphonyModel
import Testing

@Suite("SwiftSyntaxScanner & TraitResolver")
struct SwiftSyntaxAndTraitResolverTests {
    private let scanner = SwiftSyntaxScanner()
    private let resolver = TraitResolver()

    @Test("Discovers nested suites, inheritance, intersections, overloads, parameterized, and free functions")
    func fullStaticDiscoveryAndResolution() {
        let source = """
        import Simphony
        import Testing

        @Suite(.runtime(.iOS(17), .iOS(27)))
        struct OuterSuite {
            @Test func inheritsOuter() {}

            @Test(.runtime(.iOS(27)))
            func narrowsTo27() {}

            @Test(.runtime([.iOS(17, 0), .iOS(27, 3, 0)]))
            func arraySyntax() {}

            @Suite(.runtime(.iOS(27)))
            struct InnerSuite {
                @Test func inheritsBoth() {}

                @Test(.runtime(.iOS(27, 3)))
                func narrowsToMinor() {}
            }
        }

        extension OuterSuite {
            @Test(.runtime(.iOS(17)))
            func addedInExtension() {}

            @Test(arguments: [1, 2])
            func parameterized(_ value: Int) {}

            @Test(arguments: ["a"])
            func overloaded(label: String) {}

            @Test
            func overloaded() {}
        }

        @Test
        func unconstrainedFreeTest() {}
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/SampleTests.swift", targetName: "AppTests")
        let resolved = resolver.resolve(from: scan)

        #expect(resolved.diagnostics.isEmpty)

        let byID = Dictionary(uniqueKeysWithValues: resolved.tests.map { ($0.canonicalIdentifier, $0) })
        #expect(byID.count == 10)

        #expect(byID["AppTests/OuterSuite/inheritsOuter()"]?.effectiveConstraint == RuntimeConstraint(.iOS(17), .iOS(27)))
        #expect(byID["AppTests/OuterSuite/narrowsTo27()"]?.effectiveConstraint == RuntimeConstraint(.iOS(27)))
        #expect(byID["AppTests/OuterSuite/arraySyntax()"]?.effectiveConstraint == RuntimeConstraint(.iOS(17, 0), .iOS(27, 3, 0)))
        #expect(byID["AppTests/OuterSuite/InnerSuite/inheritsBoth()"]?.effectiveConstraint == RuntimeConstraint(.iOS(27)))
        #expect(byID["AppTests/OuterSuite/InnerSuite/narrowsToMinor()"]?.effectiveConstraint == RuntimeConstraint(.iOS(27, 3)))
        #expect(byID["AppTests/OuterSuite/addedInExtension()"]?.effectiveConstraint == RuntimeConstraint(.iOS(17)))
        #expect(byID["AppTests/OuterSuite/parameterized(_:)"]?.isParameterized == true)
        #expect(byID["AppTests/OuterSuite/parameterized(_:)"]?.effectiveConstraint == RuntimeConstraint(.iOS(17), .iOS(27)))
        #expect(byID["AppTests/OuterSuite/overloaded(label:)"]?.isParameterized == true)
        #expect(byID["AppTests/OuterSuite/overloaded()"]?.isParameterized == false)
        #expect(byID["AppTests/unconstrainedFreeTest()"]?.effectiveConstraint == nil)
    }

    @Test("Reports explicit error diagnostic on empty intersection across suite and test")
    func emptyIntersectionProducesDiagnostic() {
        let source = """
        import Simphony
        import Testing

        @Suite(.runtime(.iOS(17)))
        struct LegacySuite {
            @Test(.runtime(.iOS(27)))
            func impossibleTest() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/ConflictTests.swift", targetName: "AppTests")
        let resolved = resolver.resolve(from: scan)

        #expect(resolved.diagnostics.count == 1)
        #expect(resolved.diagnostics.first?.severity == .error)
        #expect(resolved.diagnostics.first?.code == .emptyRuntimeIntersection)
        #expect(resolved.tests.first?.effectiveConstraint?.isEmpty == true)
    }

    @Test("Reports explicit error diagnostics for dynamic or non-literal runtime expressions")
    func dynamicExpressionsProduceExplicitDiagnostics() {
        let source = """
        import Simphony
        import Testing

        struct DynamicTests {
            @Test(.runtime(RuntimeConfiguration.supportedVersions))
            func dynamicProperty() {}

            @Test(.runtime(dynamicVersions()))
            func dynamicFunction() {}

            @Test(.runtime(.iOS(18.2)))
            func floatVersion() {}

            @Test(.runtime())
            func emptyRuntime() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/DynamicTests.swift", targetName: "AppTests")
        let resolved = resolver.resolve(from: scan)

        let errorCodes = resolved.diagnostics.filter { $0.severity == .error }.map(\.code)
        #expect(errorCodes.count == 4)
        #expect(errorCodes.filter { $0 == .dynamicRuntimeExpression }.count == 3)
        #expect(errorCodes.filter { $0 == .invalidRuntimeArgument }.count == 1)
    }

    @Test("Rejects indirect .runtime(...) traits via constants, helpers, extensions, and ternaries without rejecting standard Swift Testing traits")
    func rejectsIndirectRuntimeTraitsAndAllowsStandardTraits() throws {
        let source = """
        import Simphony
        import Testing

        let supported: ConditionTrait = .runtime(.iOS(17), .iOS(27))
        let standardEnabled: ConditionTrait = .enabled(if: true)

        func legacyHelper() -> ConditionTrait {
            .runtime(.iOS(17))
        }

        extension Trait where Self == ConditionTrait {
            static var legacyExtension: Self {
                .runtime(.iOS(17))
            }
        }

        struct IndirectSuite {
            @Test(supported)
            func constantIndirect() {}

            @Test(legacyHelper())
            func helperIndirect() {}

            @Test(.legacyExtension)
            func extensionIndirect() {}

            @Test(true ? .runtime(.iOS(17)) : .runtime(.iOS(27)))
            func ternaryIndirect() {}

            @Test("Allowed display name", .disabled("WIP"), .tags(.smoke), standardEnabled)
            func healthyStandardTraits() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/IndirectSuite.swift", targetName: "AppTests")
        let indirectErrors = scan.diagnostics.filter { $0.code == .indirectRuntimeTrait && $0.severity == .error }
        #expect(indirectErrors.count == 4)

        let scopes = Set(indirectErrors.compactMap(\.scopeIdentifier))
        #expect(scopes == [
            "AppTests/IndirectSuite/constantIndirect()",
            "AppTests/IndirectSuite/helperIndirect()",
            "AppTests/IndirectSuite/extensionIndirect()",
            "AppTests/IndirectSuite/ternaryIndirect()",
        ])

        // Also verify cross-file indirect detection across files in the same target.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-indirect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let traitsFile = tempDir.appendingPathComponent("Traits.swift")
        let testsFile = tempDir.appendingPathComponent("NavigationTests.swift")
        try "import Simphony\nimport Testing\nlet crossFileSupported: ConditionTrait = .runtime(.iOS(17), .iOS(27))\n"
            .write(to: traitsFile, atomically: true, encoding: .utf8)
        try "import Testing\nstruct NavTests {\n    @Test(crossFileSupported)\n    func testNavigation() {}\n}\n"
            .write(to: testsFile, atomically: true, encoding: .utf8)

        let crossFileScan = try scanner.scan(filePaths: [traitsFile.path, testsFile.path], targetName: "AppTests")
        let crossFileErrors = crossFileScan.diagnostics.filter { $0.code == .indirectRuntimeTrait }
        #expect(crossFileErrors.count == 1)
        #expect(crossFileErrors.first?.scopeIdentifier == "AppTests/NavTests/testNavigation()")
    }

    @Test("Propagates transitive indirect runtime aliases and delegating helpers within and across files")
    func propagatesTransitiveIndirectRuntimeTraits() throws {
        let source = """
        import Simphony
        import Testing

        let supported: ConditionTrait = .runtime(.iOS(17), .iOS(27))
        let supportedAlias: ConditionTrait = supported
        let deepAlias: ConditionTrait = supportedAlias

        func baseHelper() -> ConditionTrait {
            .runtime(.iOS(17))
        }

        func delegatingHelper() -> ConditionTrait {
            baseHelper()
        }

        struct TransitiveSuite {
            @Test(supportedAlias)
            func twoHopAlias() {}

            @Test(deepAlias)
            func threeHopAlias() {}

            @Test(delegatingHelper())
            func delegatingHelperTest() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/TransitiveSuite.swift", targetName: "AppTests")
        let errors = scan.diagnostics.filter { $0.code == .indirectRuntimeTrait && $0.severity == .error }
        #expect(errors.count == 3)
        #expect(Set(errors.compactMap(\.scopeIdentifier)) == [
            "AppTests/TransitiveSuite/twoHopAlias()",
            "AppTests/TransitiveSuite/threeHopAlias()",
            "AppTests/TransitiveSuite/delegatingHelperTest()",
        ])

        // Transitive alias across 3 files in the same target.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-transitive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("BaseTraits.swift")
        let fileB = tempDir.appendingPathComponent("AliasTraits.swift")
        let fileC = tempDir.appendingPathComponent("FeatureTests.swift")
        try "import Simphony\nimport Testing\nlet baseRuntime: ConditionTrait = .runtime(.iOS(17), .iOS(27))\n"
            .write(to: fileA, atomically: true, encoding: .utf8)
        try "import Testing\nlet aliasedRuntime: ConditionTrait = baseRuntime\n"
            .write(to: fileB, atomically: true, encoding: .utf8)
        try "import Testing\nstruct FeatureTests {\n    @Test(aliasedRuntime)\n    func navigationWorks() {}\n}\n"
            .write(to: fileC, atomically: true, encoding: .utf8)

        let crossScan = try scanner.scan(filePaths: [fileA.path, fileB.path, fileC.path], targetName: "AppTests")
        let crossErrors = crossScan.diagnostics.filter { $0.code == .indirectRuntimeTrait }
        #expect(crossErrors.count == 1)
        #expect(crossErrors.first?.scopeIdentifier == "AppTests/FeatureTests/navigationWorks()")
    }

    @Test("Avoids name-collision false positives across owners, homonymous tags, and local shadowing")
    func avoidsNameCollisionFalsePositives() {
        let source = """
        import Simphony
        import Testing

        let supported: ConditionTrait = .runtime(.iOS(17))

        enum RuntimeTraits {
            static var supported: ConditionTrait {
                .runtime(.iOS(17))
            }
        }

        enum StandardTraits {
            static var supported: ConditionTrait {
                .enabled(if: true)
            }
        }

        struct CollisionSuite {
            @Test(StandardTraits.supported)
            func standardQualifiedNoFalsePositive() {}

            @Test(.tags(.supported))
            func homonymousTagNoFalsePositive() {}

            @Test(RuntimeTraits.supported)
            func runtimeQualifiedStillRejected() {}
        }

        struct LocalShadowSuite {
            static let supported: ConditionTrait = .enabled(if: true)

            @Test(supported)
            func shadowedLocalTraitNoFalsePositive() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/CollisionSuite.swift", targetName: "AppTests")
        let errors = scan.diagnostics.filter { $0.code == .indirectRuntimeTrait }
        #expect(errors.count == 1)
        #expect(errors.first?.scopeIdentifier == "AppTests/CollisionSuite/runtimeQualifiedStillRejected()")
    }

    @Test("Respects function-local bindings and parameter shadowing while still catching self-referencing shadow aliases")
    func respectsFunctionLocalAndParameterShadowing() {
        let source = """
        import Simphony
        import Testing

        let supported: ConditionTrait = .runtime(.iOS(17))

        func standardHelper() -> ConditionTrait {
            let supported: ConditionTrait = .enabled(if: true)
            return supported
        }

        func paramHelper(supported: Bool) -> ConditionTrait {
            .enabled(if: supported)
        }

        var computedShadow: ConditionTrait {
            let supported: ConditionTrait = .enabled(if: true)
            return supported
        }

        func forwardingShadow() -> ConditionTrait {
            let supported = supported
            return supported
        }

        struct LocalBindingSuite {
            @Test(standardHelper())
            func localVarShadowNoFalsePositive() {}

            @Test(paramHelper(supported: true))
            func paramShadowNoFalsePositive() {}

            @Test(computedShadow)
            func computedShadowNoFalsePositive() {}

            @Test(forwardingShadow())
            func forwardingShadowStillRejected() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/LocalBindingSuite.swift", targetName: "AppTests")
        let errors = scan.diagnostics.filter { $0.code == .indirectRuntimeTrait }
        #expect(errors.count == 1)
        #expect(errors.first?.scopeIdentifier == "AppTests/LocalBindingSuite/forwardingShadowStillRejected()")
    }

    @Test("Distinguishes overloaded helper functions by arity, labels, and default parameters")
    func distinguishesOverloadedHelperFunctions() {
        let source = """
        import Simphony
        import Testing

        func supported(_ version: Int) -> ConditionTrait {
            .runtime(.iOS(17))
        }

        func supported() -> ConditionTrait {
            .enabled(if: true)
        }

        func gate(ios: Int) -> ConditionTrait {
            .runtime(.iOS(17))
        }

        func gate(flag: Bool) -> ConditionTrait {
            .enabled(if: flag)
        }

        func defaulted(flag: Bool = true) -> ConditionTrait {
            .runtime(.iOS(17))
        }

        struct OverloadSuite {
            @Test(supported())
            func zeroArgStandardNoFalsePositive() {}

            @Test(supported(17))
            func oneArgRuntimeRejected() {}

            @Test(gate(flag: true))
            func labeledStandardNoFalsePositive() {}

            @Test(gate(ios: 17))
            func labeledRuntimeRejected() {}

            @Test(defaulted())
            func defaultParamRuntimeRejected() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/OverloadSuite.swift", targetName: "AppTests")
        let errors = scan.diagnostics.filter { $0.code == .indirectRuntimeTrait }
        #expect(errors.count == 3)
        #expect(Set(errors.compactMap(\.scopeIdentifier)) == [
            "AppTests/OverloadSuite/oneArgRuntimeRejected()",
            "AppTests/OverloadSuite/labeledRuntimeRejected()",
            "AppTests/OverloadSuite/defaultParamRuntimeRejected()",
        ])
    }

    @Test("Exercises parameter shadowing directly, closure parameter shadowing, and nested block scope exit")
    func exercisesParameterClosureAndNestedBlockScoping() {
        let source = """
        import Simphony
        import Testing

        let supported: ConditionTrait = .runtime(.iOS(17))
        let standard: ConditionTrait = .enabled(if: true)

        func directParamShadow(supported: ConditionTrait) -> ConditionTrait {
            supported
        }

        func closureParamShadow() -> ConditionTrait {
            let transform: (ConditionTrait) -> ConditionTrait = { supported in
                supported
            }
            return transform(standard)
        }

        func nestedBlockExitedShadow() -> ConditionTrait {
            if true {
                let supported: ConditionTrait = .enabled(if: true)
                _ = supported
            }
            return supported
        }

        struct DetailedScopeSuite {
            @Test(directParamShadow(supported: standard))
            func directParamNoFalsePositive() {}

            @Test(closureParamShadow())
            func closureParamNoFalsePositive() {}

            @Test(nestedBlockExitedShadow())
            func nestedBlockExitStillRejected() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/DetailedScopeSuite.swift", targetName: "AppTests")
        let errors = scan.diagnostics.filter { $0.code == .indirectRuntimeTrait }
        #expect(errors.count == 1)
        #expect(errors.first?.scopeIdentifier == "AppTests/DetailedScopeSuite/nestedBlockExitStillRejected()")
    }

    @Test("Matches trailing closure calls to labeled parameters without false positives on standard helpers")
    func matchesTrailingClosureCallsWithExternalLabels() {
        let source = """
        import Simphony
        import Testing

        func runtimeGate(check: () -> Bool) -> ConditionTrait {
            .runtime(.iOS(17), .iOS(27))
        }

        func runtimeGateWithPrefix(_ version: Int, check: () -> Bool) -> ConditionTrait {
            .runtime(.iOS(17), .iOS(27))
        }

        func runtimeGateMulti(check: () -> Bool, fallback: () -> Bool) -> ConditionTrait {
            .runtime(.iOS(17), .iOS(27))
        }

        func standardGate(check: () -> Bool) -> ConditionTrait {
            .enabled(if: check())
        }

        struct TrailingClosureSuite {
            @Test(runtimeGate { true })
            func singleTrailingClosureRejected() {}

            @Test(runtimeGate(check: { true }))
            func explicitLabeledClosureRejected() {}

            @Test(runtimeGateWithPrefix(17) { true })
            func prefixArgWithTrailingClosureRejected() {}

            @Test(runtimeGateMulti { true } fallback: { false })
            func multipleTrailingClosuresRejected() {}

            @Test(standardGate { true })
            func standardTrailingClosureNoFalsePositive() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/TrailingClosureSuite.swift", targetName: "AppTests")
        let errors = scan.diagnostics.filter { $0.code == .indirectRuntimeTrait }
        #expect(errors.count == 4)
        #expect(Set(errors.compactMap(\.scopeIdentifier)) == [
            "AppTests/TrailingClosureSuite/singleTrailingClosureRejected()",
            "AppTests/TrailingClosureSuite/explicitLabeledClosureRejected()",
            "AppTests/TrailingClosureSuite/prefixArgWithTrailingClosureRejected()",
            "AppTests/TrailingClosureSuite/multipleTrailingClosuresRejected()",
        ])
    }

    @Test("Normalizes backtick-escaped labels and recognizes Swift parameter packs as variable-arity")
    func handlesEscapedLabelsAndParameterPacks() {
        let source = """
        import Simphony
        import Testing

        func escapedLabel(`default`: Int) -> ConditionTrait {
            .runtime(.iOS(17))
        }

        func packRuntime<each T>(_ args: repeat each T) -> ConditionTrait {
            .runtime(.iOS(17))
        }

        func packStandard<each T>(_ args: repeat each T) -> ConditionTrait {
            .enabled(if: true)
        }

        struct EscapedAndPackSuite {
            @Test(escapedLabel(default: 17))
            func escapedLabelCallRejected() {}

            @Test(packRuntime(1, true))
            func multiArgPackCallRejected() {}

            @Test(packRuntime())
            func emptyPackCallRejected() {}

            @Test(packStandard(1, true))
            func standardPackNoFalsePositive() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/EscapedAndPackSuite.swift", targetName: "AppTests")
        let errors = scan.diagnostics.filter { $0.code == .indirectRuntimeTrait }
        #expect(errors.count == 3)
        #expect(Set(errors.compactMap(\.scopeIdentifier)) == [
            "AppTests/EscapedAndPackSuite/escapedLabelCallRejected()",
            "AppTests/EscapedAndPackSuite/multiArgPackCallRejected()",
            "AppTests/EscapedAndPackSuite/emptyPackCallRejected()",
        ])
    }

    @Test("Handles compound function references, escaped local bindings, and escaped owner type names")
    func handlesCompoundFunctionReferencesAndEscapedScopes() {
        let source = """
        import Simphony
        import Testing

        let supported: ConditionTrait = .runtime(.iOS(17))

        func compoundRuntime(version: Int) -> ConditionTrait {
            .runtime(.iOS(17))
        }

        enum `default` {
            static let gated: ConditionTrait = .runtime(.iOS(17))
        }

        func escapedLocalShadow() -> ConditionTrait {
            let `supported`: ConditionTrait = .enabled(if: true)
            return `supported`
        }

        func escapedClosureShadow() -> ConditionTrait {
            let transform: (ConditionTrait) -> ConditionTrait = { `supported` in `supported` }
            return transform(.enabled(if: true))
        }

        struct CompoundAndEscapedSuite {
            @Test(compoundRuntime(version:)(17))
            func compoundRefCallRejected() {}

            @Test(`default`.gated)
            func escapedOwnerRejected() {}

            @Test(escapedLocalShadow())
            func escapedLocalShadowNoFalsePositive() {}

            @Test(escapedClosureShadow())
            func escapedClosureShadowNoFalsePositive() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/CompoundAndEscapedSuite.swift", targetName: "AppTests")
        let errors = scan.diagnostics.filter { $0.code == .indirectRuntimeTrait }
        #expect(errors.count == 2)
        #expect(Set(errors.compactMap(\.scopeIdentifier)) == [
            "AppTests/CompoundAndEscapedSuite/compoundRefCallRejected()",
            "AppTests/CompoundAndEscapedSuite/escapedOwnerRejected()",
        ])
    }

    @Test("Retains callable values and unapplied functions when same-named overloads coexist")
    func retainsCallableValuesAndUnappliedFunctionsAcrossOverloads() {
        let source = """
        import Simphony
        import Testing

        let callableGate: (String) -> ConditionTrait = { _ in .runtime(.iOS(17)) }

        func callableGate(_ version: Int) -> ConditionTrait {
            .enabled(if: true)
        }

        let unappliedRef: ConditionTrait = .enabled(if: true)

        func unappliedRef(_ version: Int) -> ConditionTrait {
            .runtime(.iOS(17))
        }

        func invokeUnappliedRef() -> ConditionTrait {
            let fn: (Int) -> ConditionTrait = unappliedRef
            return fn(17)
        }

        func variadicClosures(_ checks: (() -> Bool)...) -> ConditionTrait {
            .runtime(.iOS(17))
        }

        struct CallableAndRefSuite {
            @Test(callableGate("release"))
            func callableValueCoexistingWithFunctionRejected() {}

            @Test(invokeUnappliedRef())
            func unappliedFunctionCoexistingWithValueRejected() {}

            @Test(variadicClosures({ true }) { false })
            func variadicTrailingClosureRejected() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/CallableAndRefSuite.swift", targetName: "AppTests")
        let errors = scan.diagnostics.filter { $0.code == .indirectRuntimeTrait }
        #expect(errors.count == 3)
        #expect(Set(errors.compactMap(\.scopeIdentifier)) == [
            "AppTests/CallableAndRefSuite/callableValueCoexistingWithFunctionRejected()",
            "AppTests/CallableAndRefSuite/unappliedFunctionCoexistingWithValueRejected()",
            "AppTests/CallableAndRefSuite/variadicTrailingClosureRejected()",
        ])
    }

    @Test("Preserves runtime detection for unbound instance-method calls")
    func detectsUnboundInstanceMethodCalls() {
        let source = """
        import Simphony
        import Testing

        struct Gates {
            func supported() -> ConditionTrait {
                .runtime(.iOS(17))
            }

            func labeled(version: Int) -> ConditionTrait {
                .runtime(.iOS(17))
            }

            static func standard() -> ConditionTrait {
                .enabled(if: true)
            }

            static func standard(_ version: Int) -> ConditionTrait {
                .runtime(.iOS(17))
            }
        }

        func partialBoundHelper() -> ConditionTrait {
            let bound = Gates.labeled(Gates())
            return bound(17)
        }

        struct UnboundMethodSuite {
            @Test(Gates.supported(Gates())())
            func unboundZeroArgInstanceMethodRejected() {}

            @Test(partialBoundHelper())
            func partiallyAppliedInstanceMethodRejected() {}

            @Test(Gates.standard())
            func staticZeroArgOverloadNoFalsePositive() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/UnboundMethodSuite.swift", targetName: "AppTests")
        let errors = scan.diagnostics.filter { $0.code == .indirectRuntimeTrait }
        #expect(errors.count == 2)
        #expect(Set(errors.compactMap(\.scopeIdentifier)) == [
            "AppTests/UnboundMethodSuite/unboundZeroArgInstanceMethodRejected()",
            "AppTests/UnboundMethodSuite/partiallyAppliedInstanceMethodRejected()",
        ])
    }
}
