import Foundation
import SimphonyCore
import SimphonyModel
import Testing

@Suite("XcodeInventoryParser & TestCorrelator")
struct XcodeInventoryAndCorrelationTests {
    private let parser = XcodeInventoryParser()
    private let scanner = SwiftSyntaxScanner()
    private let resolver = TraitResolver()
    private let correlator = TestCorrelator()

    @Test("Parses clean flat enumeration JSON with enabled and disabled tests")
    func parsesValidInventory() throws {
        let json = """
        {
          "errors": [],
          "values": [
            {
              "testPlan": "AppTests",
              "enabledTests": [
                { "identifier": "AppTests/SuiteA/testOne()" },
                { "identifier": "AppTests/SuiteA/testTwo(value:)" }
              ],
              "disabledTests": [
                { "identifier": "AppTests/SuiteA/disabledTest()" }
              ]
            }
          ]
        }
        """

        let inventory = try parser.parse(data: Data(json.utf8))
        #expect(inventory.testPlans == ["AppTests"])
        #expect(inventory.enabledIdentifiers == [
            "AppTests/SuiteA/testOne()",
            "AppTests/SuiteA/testTwo(value:)",
        ])
        #expect(inventory.disabledIdentifiers == ["AppTests/SuiteA/disabledTest()"])
    }

    @Test("Rejects enumeration JSON with non-empty errors even when xcodebuild exited 0")
    func rejectsInventoryWithErrors() {
        let json = """
        {
          "errors": [
            "xctest encountered an error: Failed to create a bundle instance."
          ],
          "values": [
            {
              "testPlan": "AppTests",
              "enabledTests": [
                { "identifier": "AppTests" }
              ],
              "disabledTests": []
            }
          ]
        }
        """

        #expect {
            try parser.parse(data: Data(json.utf8))
        } throws: { error in
            guard case let DiscoveryError.inventoryContainsErrors(errors) = error else {
                return false
            }
            return errors.count == 1
        }
    }

    @Test("Detects ambiguous static identifiers and uncorrelated inventory entries")
    func detectsAmbiguityAndUncorrelatedInventory() {
        let source = """
        import Simphony
        import Testing

        struct AmbiguousSuite {
            @Test(.runtime(.iOS(17)), arguments: [1])
            func sameLabel(x: Int) {}

            @Test(.runtime(.iOS(27)), arguments: ["a"])
            func sameLabel(x: String) {}

            @Test
            func uniqueTest() {}

            @Test
            func conditionalExcluded() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/Ambiguous.swift", targetName: "AppTests")
        let staticResult = resolver.resolve(from: scan)

        let inventory = XcodeTestInventory(
            testPlans: ["AppTests"],
            enabledIdentifiers: [
                "AppTests/AmbiguousSuite/sameLabel(x:)",
                "AppTests/AmbiguousSuite/uniqueTest()",
                "AppTests/UnknownSuite/missingFromSyntax()",
            ]
        )

        let validated = correlator.correlate(staticResult: staticResult, inventory: inventory)
        #expect(validated.validationMode == .validated)
        #expect(validated.hasErrors)
        #expect(validated.tests.map(\.identifier) == ["AppTests/AmbiguousSuite/uniqueTest()"])
        #expect(validated.diagnostics.contains { $0.code == .ambiguousTestIdentifier && $0.severity == .error })
        #expect(validated.diagnostics.contains { $0.code == .uncorrelatedInventoryTest && $0.severity == .error })
        #expect(validated.diagnostics.contains { $0.code == .uncorrelatedStaticTest && $0.severity == .warning })

        let provisional = correlator.correlate(staticResult: staticResult, inventory: nil)
        #expect(provisional.validationMode == .provisional)
        #expect(provisional.hasErrors)
        #expect(provisional.diagnostics.contains { $0.code == .ambiguousTestIdentifier && $0.severity == .error })
    }

    @Test("Treats non-Swift-Testing (XCTest) inventory entries as warnings instead of blocking errors")
    func ignoresXCTestInventoryEntriesWithWarning() {
        let source = """
        import Simphony
        import Testing

        struct SwiftSuite {
            @Test(.runtime(.iOS(27)))
            func swiftTest() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/SwiftSuite.swift", targetName: "AppTests")
        let staticResult = resolver.resolve(from: scan)

        let inventory = XcodeTestInventory(
            testPlans: ["AppTests"],
            enabledIdentifiers: [
                "AppTests/FBSnapshotTestCase",
                "AppTests/LegacyXCTest/testLegacyBehavior",
                "AppTests/SwiftSuite/swiftTest()",
            ]
        )

        let validated = correlator.correlate(staticResult: staticResult, inventory: inventory)
        #expect(validated.validationMode == .validated)
        #expect(!validated.hasErrors)
        #expect(validated.tests.map(\.identifier) == ["AppTests/SwiftSuite/swiftTest()"])

        let warnings = validated.diagnostics.filter { $0.severity == .warning }
        #expect(warnings.count == 2)
    }

    @Test("Drops static diagnostics of tests disabled or excluded from authoritative Xcode inventory")
    func dropsDiagnosticsOfExcludedInventoryTests() {
        let source = """
        import Simphony
        import Testing

        struct MixedSuite {
            @Test(.runtime(.iOS(27)))
            func enabledHealthy() {}

            @Test(.runtime(.iOS(17)), .runtime(.iOS(27)))
            func disabledImpossible() {}

            @Test(.runtime(dynamicVar))
            func compiledOutDynamic() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/Mixed.swift", targetName: "AppTests")
        let staticResult = resolver.resolve(from: scan)

        // Provisional discovery sees both errors.
        let provisional = correlator.correlate(staticResult: staticResult, inventory: nil)
        #expect(provisional.hasErrors)

        // Validated inventory enables only enabledHealthy(); disabledImpossible() is in disabledTests and compiledOutDynamic() is absent (#if).
        let inventory = XcodeTestInventory(
            testPlans: ["AppTests"],
            enabledIdentifiers: ["AppTests/MixedSuite/enabledHealthy()"],
            disabledIdentifiers: ["AppTests/MixedSuite/disabledImpossible()"]
        )

        let validated = correlator.correlate(staticResult: staticResult, inventory: inventory)
        #expect(!validated.hasErrors)
        #expect(validated.tests.map(\.identifier) == ["AppTests/MixedSuite/enabledHealthy()"])
    }
}
