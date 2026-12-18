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

    @Test("Treats Quick dynamic XCTest inventory entries with parentheses as warnings instead of errors")
    func ignoresQuickDynamicInventoryEntriesWithWarning() {
        let source = """
        import Simphony
        import Testing

        @Suite(.runtime(.iOS(26), .iOS(27)))
        struct IncomeReportDocumentViewRuntimeTests {
            @Test("Shows PDF document with pages, spaces, and #symbols")
            func showPDFDataLoadsDocumentWithPages() {}
        }
        """

        let scan = scanner.scan(
            source: source,
            filePath: "/Tests/IncomeReportDocumentViewRuntimeTests.swift",
            targetName: "C6Profile-Tests"
        )
        let staticResult = resolver.resolve(from: scan)

        let inventory = XcodeTestInventory(
            testPlans: ["C6Profile-Example"],
            enabledIdentifiers: [
                "C6Profile-Tests/AsyncSpec",
                "C6Profile-Tests/FBSnapshotTestCase",
                "C6Profile-Tests/QuickSpec",
                "C6Profile-Tests/_QuickSpecBase",
                "C6Profile-Tests/BankDataViewTests/#show, should have a valid snapshot()",
                "C6Profile-Tests/C6ProfileCoordinatorTests/#start(with navigationType:), should set delegate()",
                "C6Profile-Tests/IncomeReportDocumentViewControllerTests/#shareIncomeReport(pdfData:), should call share(contentsOf:) from C6Shareable()",
                "C6Profile-Tests/YellowProfileCoordinatorTests/presentToast(type:_, text:_), should set toast correctly()",
                "C6Profile-Tests/YellowProfileServiceTests/getUserImage, should have the right values()",
                "C6Profile-Tests/YellowProfileViewControllerTests/viewWillAppear, should setup nav bar()",
                "C6Profile-Tests/APITests/GET /users/profile, returns 200/OK()",
                "C6Profile-Tests/MySpec/#foo, should render `bar`()",
                "C6Profile-Tests/MySpec/#foo, unclosed `bar()",
                "C6Profile-Tests/IncomeReportDocumentViewRuntimeTests/showPDFDataLoadsDocumentWithPages()",
            ]
        )

        let validated = correlator.correlate(staticResult: staticResult, inventory: inventory)
        #expect(validated.validationMode == .validated)
        #expect(!validated.hasErrors)
        #expect(validated.tests.map(\.identifier) == [
            "C6Profile-Tests/IncomeReportDocumentViewRuntimeTests/showPDFDataLoadsDocumentWithPages()",
        ])

        let warnings = validated.diagnostics.filter {
            $0.severity == .warning && $0.code == .uncorrelatedInventoryTest
        }
        #expect(warnings.count == 13)
    }

    @Test("Treats scanned XCTestCase and QuickSpec methods with Swift-like signatures as warnings while keeping real Swift Testing errors")
    func ignoresScannedXCTestAndQuickSubclassesButErrorsOnUncorrelatedSwiftTesting() {
        let source = """
        import Simphony
        import Testing
        import XCTest

        final class LegacyXCTests: XCTestCase {
            func testLegacyBehavior() {}
        }

        final class CustomBaseTests: CustomSnapshotTestCase {
            func testSnapshot() {}
        }

        @objc(ObjCAliasedTests)
        final class AliasedXCTests: XCTestCase {
            func testAliased() {}
        }

        final class SingleWordSpec: QuickSpec {
            override class func spec() {
                it("works") {}
                it("a/b") {}
            }
        }

        final class SendableOnlyClass: Sendable {}

        final class ClassWithExtensionTest: CustomProtocol {}

        extension ClassWithExtensionTest {
            @Test
            func declaredTest() {}
        }

        final class OuterWithNestedSuite: Marker {
            @Suite
            struct Inner {}
        }

        final class OuterWithSuiteExtension: Marker {
            struct Inner {}
        }

        @Suite
        extension OuterWithSuiteExtension.Inner {}

        struct SwiftSuite {
            @Test(.runtime(.iOS(26)))
            func swiftTest() {}
        }
        """

        let scan = scanner.scan(source: source, filePath: "/Tests/MixedTests.swift", targetName: "AppTests")
        let staticResult = resolver.resolve(from: scan)

        let xctestOnlyInventory = XcodeTestInventory(
            testPlans: ["AppTests"],
            enabledIdentifiers: [
                "AppTests/LegacyXCTests/testLegacyBehavior()",
                "AppTests/CustomBaseTests/testSnapshot()",
                "AppTests/ObjCAliasedTests/testAliased()",
                "AppTests/SingleWordSpec/works()",
                "AppTests/SingleWordSpec/a/b()",
                "AppTests/ClassWithExtensionTest/declaredTest()",
                "AppTests/SwiftSuite/swiftTest()",
            ]
        )

        let cleanResult = correlator.correlate(staticResult: staticResult, inventory: xctestOnlyInventory)
        #expect(!cleanResult.hasErrors)
        #expect(cleanResult.tests.map(\.identifier) == [
            "AppTests/ClassWithExtensionTest/declaredTest()",
            "AppTests/SwiftSuite/swiftTest()",
        ])
        let skippedWarnings = cleanResult.diagnostics.filter {
            $0.severity == .warning && $0.code == .uncorrelatedInventoryTest
        }
        #expect(skippedWarnings.count == 5)

        // Real uncorrelated Swift Testing tests must still fail correlation with .error.
        let missingSwiftTestingInventory = XcodeTestInventory(
            testPlans: ["AppTests"],
            enabledIdentifiers: [
                "AppTests/SwiftSuite/swiftTest()",
                "AppTests/ClassWithExtensionTest/declaredTest()",
                "AppTests/UnknownSuite/missingFromSyntax()",
                "AppTests/UnknownSuite/missingWithParams(_:label:)",
                "AppTests/missingFreeFunction()",
                "AppTests/🧪Suite/🧪missingEmojiTest(🏷️:)",
                "AppTests/SwiftSuite/keywordParam(for:class:self:)",
                "AppTests/SwiftSuite/`renders (empty)`()",
                "AppTests/`Suite / v1.0`/`handles / and (parens)`(`key: value`:)",
                "AppTests/OuterWithNestedSuite/Inner/missingInNestedSuite()",
                "AppTests/OuterWithSuiteExtension/Inner/missingInExtensionSuite()",
                "AppTests/SwiftSuite/missingFromSwiftSuite()",
                "AppTests/SendableOnlyClass/missingFromSendableClass()",
                "AppTests/ClassWithExtensionTest/missingInExtension()",
            ]
        )

        let errorResult = correlator.correlate(staticResult: staticResult, inventory: missingSwiftTestingInventory)
        #expect(errorResult.hasErrors)
        let uncorrelatedErrors = errorResult.diagnostics.filter {
            $0.severity == .error && $0.code == .uncorrelatedInventoryTest
        }
        #expect(Set(uncorrelatedErrors.compactMap(\.scopeIdentifier)) == [
            "AppTests/UnknownSuite/missingFromSyntax()",
            "AppTests/UnknownSuite/missingWithParams(_:label:)",
            "AppTests/missingFreeFunction()",
            "AppTests/🧪Suite/🧪missingEmojiTest(🏷️:)",
            "AppTests/SwiftSuite/keywordParam(for:class:self:)",
            "AppTests/SwiftSuite/`renders (empty)`()",
            "AppTests/`Suite / v1.0`/`handles / and (parens)`(`key: value`:)",
            "AppTests/OuterWithNestedSuite/Inner/missingInNestedSuite()",
            "AppTests/OuterWithSuiteExtension/Inner/missingInExtensionSuite()",
            "AppTests/SwiftSuite/missingFromSwiftSuite()",
            "AppTests/SendableOnlyClass/missingFromSendableClass()",
            "AppTests/ClassWithExtensionTest/missingInExtension()",
        ])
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
