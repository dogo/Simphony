import Foundation
import SimphonyCore
import SimphonyModel
import Testing

@Suite("ProjectResolver & DiscoveryService Fixtures")
struct ProjectResolverFixtureTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Discovery
            .deletingLastPathComponent() // SimphonyCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // CLI
            .deletingLastPathComponent() // repo root
    }

    @Test("Resolves multi-target .xcodeproj fixture")
    func resolvesXcodeProjectFixture() throws {
        let projectPath = Self.repoRoot
            .appendingPathComponent("Fixtures/XcodeProject/PoC1Fixture.xcodeproj")
            .path

        let resolved = try ProjectResolver().resolve(
            container: .project(projectPath),
            scheme: "PoC1FixtureTests"
        )

        #expect(resolved.diagnostics.isEmpty)
        #expect(resolved.testTargets.map(\.name) == ["PoC1FixtureExtraTests", "PoC1FixtureTests"])
        #expect(resolved.testTargets[0].sourceFiles.map { URL(fileURLWithPath: $0).lastPathComponent } == ["ExtraTargetTests.swift"])
        #expect(resolved.testTargets[1].sourceFiles.map { URL(fileURLWithPath: $0).lastPathComponent } == ["RuntimeTraitFixtureTests.swift"])
    }

    @Test("Resolves .xcworkspace fixture and correlates 26/26 identifiers with Xcode enumeration")
    func resolvesWorkspaceAndCorrelatesWithInventory() throws {
        let workspacePath = Self.repoRoot
            .appendingPathComponent("Fixtures/XcodeWorkspace/PoC2Workspace.xcworkspace")
            .path

        let inventory = XcodeTestInventory(
            testPlans: ["PoC1FixtureTests"],
            enabledIdentifiers: [
                "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS17()",
                "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()",
                "PoC1FixtureTests/OuterNavigationSuite/InnerIOS27Suite/emptyIntersectionWithInnerSuite()",
                "PoC1FixtureTests/OuterNavigationSuite/InnerIOS27Suite/inheritsInnerAndOuter()",
                "PoC1FixtureTests/OuterNavigationSuite/InnerIOS27Suite/narrowsToMinor27_3()",
                "PoC1FixtureTests/OuterNavigationSuite/inheritsOuterSuite()",
                "PoC1FixtureTests/OuterNavigationSuite/narrowsToIOS17()",
                "PoC1FixtureTests/OuterNavigationSuite/narrowsToIOS27()",
                "PoC1FixtureTests/OverloadedRuntimeTests/overloaded()",
                "PoC1FixtureTests/OverloadedRuntimeTests/overloaded(label:)",
                "PoC1FixtureTests/OverloadedRuntimeTests/overloaded(value:)",
                "PoC1FixtureTests/TopLevelRuntimeTests/disjointTraitsOnSameTest()",
                "PoC1FixtureTests/TopLevelRuntimeTests/majorIOS17Only()",
                "PoC1FixtureTests/TopLevelRuntimeTests/majorIOS27Only()",
                "PoC1FixtureTests/TopLevelRuntimeTests/minorIOS17_0()",
                "PoC1FixtureTests/TopLevelRuntimeTests/minorIOS17_1NeverMatchesHere()",
                "PoC1FixtureTests/TopLevelRuntimeTests/minorIOS27_2NeverMatchesHere()",
                "PoC1FixtureTests/TopLevelRuntimeTests/minorIOS27_3()",
                "PoC1FixtureTests/TopLevelRuntimeTests/overlappingTraitsAND()",
                "PoC1FixtureTests/TopLevelRuntimeTests/parameterizedOnIOS27_3(style:)",
                "PoC1FixtureTests/TopLevelRuntimeTests/patchIOS17_0_0()",
                "PoC1FixtureTests/TopLevelRuntimeTests/patchIOS27_3_0()",
                "PoC1FixtureTests/TopLevelRuntimeTests/patchIOS27_3_1NeverMatchesHere()",
                "PoC1FixtureTests/TopLevelRuntimeTests/unconstrainedRunsEverywhere()",
                "PoC1FixtureTests/TopLevelRuntimeTests/unionIOS17Or27()",
                "PoC1FixtureTests/freeFunctionOnIOS27_3()",
            ]
        )

        let report = try DiscoveryService().discoverValidated(
            container: .workspace(workspacePath),
            scheme: "PoC1FixtureTests",
            inventory: inventory
        )

        #expect(report.validationMode == .validated)
        #expect(report.tests.count == 26)

        // Zero correlation or ambiguity issues; only the 2 intentional disjoint-constraint fixture tests report emptyRuntimeIntersection.
        let nonIntersectionDiagnostics = report.diagnostics.filter { $0.code != .emptyRuntimeIntersection }
        #expect(nonIntersectionDiagnostics.isEmpty)

        let emptyIntersections = report.diagnostics.filter { $0.code == .emptyRuntimeIntersection }
        #expect(emptyIntersections.count == 2)

        let byID = Dictionary(uniqueKeysWithValues: report.tests.map { ($0.identifier, $0) })
        #expect(byID["PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS17()"]?.effectiveConstraint == RuntimeConstraint(.iOS(17)))
        #expect(byID["PoC1FixtureTests/OuterNavigationSuite/InnerIOS27Suite/narrowsToMinor27_3()"]?.effectiveConstraint == RuntimeConstraint(.iOS(27, 3)))
        #expect(byID["PoC1FixtureTests/TopLevelRuntimeTests/unconstrainedRunsEverywhere()"]?.effectiveConstraint == nil)
        #expect(byID["PoC1FixtureTests/freeFunctionOnIOS27_3()"]?.effectiveConstraint == RuntimeConstraint(.iOS(27, 3)))
    }

    private static var tuistWorkspacePath: String {
        repoRoot
            .appendingPathComponent("Fixtures/TuistProject/TuistFixture.xcworkspace")
            .path
    }

    @Test(
        "Resolves Tuist-generated workspace when generated on disk",
        .enabled(if: FileManager.default.fileExists(atPath: tuistWorkspacePath), "Tuist fixture workspace not generated on disk")
    )
    func resolvesTuistWorkspaceFixtureIfPresent() throws {
        let workspacePath = Self.tuistWorkspacePath

        let inventory = XcodeTestInventory(
            testPlans: ["TuistFixture-Workspace"],
            enabledIdentifiers: [
                "TuistFixtureTests/TuistRuntimeTests/NestedTuistSuite/nestedOnIOS27()",
                "TuistFixtureTests/TuistRuntimeTests/greetingOnIOS17()",
                "TuistFixtureTests/TuistRuntimeTests/greetingOnIOS27_3()",
                "TuistFixtureTests/unconstrainedTuistTest()",
            ]
        )

        let report = try DiscoveryService().discoverValidated(
            container: .workspace(workspacePath),
            scheme: "TuistFixture-Workspace",
            inventory: inventory
        )

        #expect(report.validationMode == .validated)
        #expect(!report.hasErrors)
        #expect(report.diagnostics.isEmpty)
        #expect(report.tests.count == 4)

        let byID = Dictionary(uniqueKeysWithValues: report.tests.map { ($0.identifier, $0) })
        #expect(byID["TuistFixtureTests/TuistRuntimeTests/NestedTuistSuite/nestedOnIOS27()"]?.effectiveConstraint == RuntimeConstraint(.iOS(27)))
        #expect(byID["TuistFixtureTests/TuistRuntimeTests/greetingOnIOS17()"]?.effectiveConstraint == RuntimeConstraint(.iOS(17)))
        #expect(byID["TuistFixtureTests/TuistRuntimeTests/greetingOnIOS27_3()"]?.effectiveConstraint == RuntimeConstraint(.iOS(27, 3)))
        #expect(byID["TuistFixtureTests/unconstrainedTuistTest()"]?.effectiveConstraint == nil)
    }

    @Test("Throws descriptive error when container or scheme does not exist")
    func missingContainerAndSchemeErrors() {
        let resolver = ProjectResolver()

        #expect {
            try resolver.resolve(container: .project("/nonexistent/Missing.xcodeproj"), scheme: "AppTests")
        } throws: { error in
            if case DiscoveryError.containerNotFound = error {
                return true
            }
            return false
        }

        let projectPath = Self.repoRoot
            .appendingPathComponent("Fixtures/XcodeProject/PoC1Fixture.xcodeproj")
            .path

        #expect {
            try resolver.resolve(container: .project(projectPath), scheme: "DoesNotExist")
        } throws: { error in
            if case let DiscoveryError.schemeNotFound(scheme, _) = error {
                return scheme == "DoesNotExist"
            }
            return false
        }
    }
}
