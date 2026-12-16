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
}
