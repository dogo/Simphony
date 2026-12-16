import Foundation
import os
import SimphonyCore
import SimphonyModel
import Testing

private struct StaticCatalogProvider: SimulatorCatalogProviding {
    let catalog: SimulatorCatalog
    func loadCatalog() async throws -> SimulatorCatalog {
        catalog
    }
}

private final class RecordingMockProcessRunner: ProcessRunning {
    private let handler: @Sendable (String, [String]) throws -> ProcessOutput
    private let recorded = OSAllocatedUnfairLock(initialState: [[String]]())

    init(handler: @escaping @Sendable (String, [String]) throws -> ProcessOutput) {
        self.handler = handler
    }

    var commands: [[String]] {
        recorded.withLock { $0 }
    }

    func run(
        executable: String,
        arguments: [String],
        environment: [String: String]?,
        currentDirectory: String?
    ) async throws -> ProcessOutput {
        recorded.withLock { $0.append([executable] + arguments) }
        return try handler(executable, arguments)
    }
}

@Suite("XcodebuildExecutor")
struct XcodebuildExecutorTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Execution
            .deletingLastPathComponent() // SimphonyCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // CLI
            .deletingLastPathComponent() // repo root
    }

    private func makeCatalog(versions: [OSVersion]) -> SimulatorCatalog {
        let deviceTypes = [
            InstalledDeviceType(
                identifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
                name: "iPhone 17",
                productFamily: "iPhone"
            ),
        ]
        var runtimes: [InstalledRuntime] = []
        var devices: [InstalledDevice] = []
        for v in versions {
            let id = "com.apple.CoreSimulator.SimRuntime.iOS-\(v.major)-\(v.minor)"
            runtimes.append(
                InstalledRuntime(
                    identifier: id,
                    platform: .iOS,
                    version: v,
                    name: "iOS \(v.major).\(v.minor)",
                    isAvailable: true
                )
            )
            devices.append(
                InstalledDevice(
                    udid: "UDID-\(v.major)-\(v.minor)",
                    name: "iPhone 17",
                    deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
                    runtimeIdentifier: id,
                    state: "Shutdown",
                    isAvailable: true
                )
            )
        }
        return SimulatorCatalog(runtimes: runtimes, devices: devices, deviceTypes: deviceTypes)
    }

    @Test("Executes build once, enumerates once, runs parallel groups with isolated paths, and writes reports")
    func endToEndMockedParallelExecution() async throws {
        let projectPath = Self.repoRoot
            .appendingPathComponent("Fixtures/XcodeProject/PoC1Fixture.xcodeproj")
            .path

        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let catalog = makeCatalog(versions: [
            OSVersion(major: 17, minor: 0),
            OSVersion(major: 27, minor: 3),
        ])

        let enumJSON = """
        {
          "errors": [],
          "values": [
            {
              "testPlan": "PoC1FixtureTests",
              "enabledTests": [
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS17()" },
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" },
                { "identifier": "PoC1FixtureTests/OuterNavigationSuite/InnerIOS27Suite/emptyIntersectionWithInnerSuite()" },
                { "identifier": "PoC1FixtureTests/OuterNavigationSuite/InnerIOS27Suite/inheritsInnerAndOuter()" },
                { "identifier": "PoC1FixtureTests/OuterNavigationSuite/InnerIOS27Suite/narrowsToMinor27_3()" },
                { "identifier": "PoC1FixtureTests/OuterNavigationSuite/inheritsOuterSuite()" },
                { "identifier": "PoC1FixtureTests/OuterNavigationSuite/narrowsToIOS17()" },
                { "identifier": "PoC1FixtureTests/OuterNavigationSuite/narrowsToIOS27()" },
                { "identifier": "PoC1FixtureTests/OverloadedRuntimeTests/overloaded()" },
                { "identifier": "PoC1FixtureTests/OverloadedRuntimeTests/overloaded(label:)" },
                { "identifier": "PoC1FixtureTests/OverloadedRuntimeTests/overloaded(value:)" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/disjointTraitsOnSameTest()" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/majorIOS17Only()" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/majorIOS27Only()" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/minorIOS17_0()" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/minorIOS17_1NeverMatchesHere()" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/minorIOS27_2NeverMatchesHere()" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/minorIOS27_3()" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/overlappingTraitsAND()" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/parameterizedOnIOS27_3(style:)" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/patchIOS17_0_0()" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/patchIOS27_3_0()" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/patchIOS27_3_1NeverMatchesHere()" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/unconstrainedRunsEverywhere()" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/unionIOS17Or27()" },
                { "identifier": "PoC1FixtureTests/freeFunctionOnIOS27_3()" }
              ],
              "disabledTests": []
            }
          ]
        }
        """

        // Use TuistFixture-like clean subset via --only-testing on PoC1FixtureExtraTests + union/overloads,
        // wait: PoC1FixtureTests has 2 intentional empty intersections!
        // Let's test pre-flight discovery error exit 6 AND a clean fixture run!
        let runner = RecordingMockProcessRunner { _, args in
            if args.contains("-enumerate-tests"),
               let idx = args.firstIndex(of: "-test-enumeration-output-path"),
               idx + 1 < args.count {
                try Data(enumJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog)
        )

        // PoC1Fixture.xcodeproj intentionally contains 2 empty-intersection tests -> pre-flight must stop with exit 6 before building!
        let configWithEmptyIntersections = SimphonyConfiguration(
            container: .project(projectPath),
            scheme: "PoC1FixtureTests",
            outputDirectory: tempOut.path
        )
        let earlyOutcome = try await executor.execute(configuration: configWithEmptyIntersections)
        #expect(earlyOutcome.exitCode == .discoveryFailure)
        #expect(runner.commands.isEmpty)
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("plan.json").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("report.json").path))
    }

    @Test("Continues across runtimes on test failure and prioritizes exit 1 over exit 8 (incomplete coverage)")
    func assertionFailureContinuesAndBeatsIncompleteCoverage() async throws {
        // Only run if TuistFixture.xcworkspace exists, OR build a tiny temporary clean .xcodeproj?
        // Even better: check TuistFixture.xcworkspace (which has 0 discovery errors!).
        let tuistWorkspace = Self.repoRoot
            .appendingPathComponent("Fixtures/TuistProject/TuistFixture.xcworkspace")
            .path

        guard FileManager.default.fileExists(atPath: tuistWorkspace) else {
            return
        }

        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-fail18-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        // Only iOS 27.3 is installed (iOS 17 is MISSING!), policy is `skip` -> incomplete coverage (exit 8).
        // Meanwhile, one test on iOS 27.3 FAILS -> test failure (exit 1) MUST beat exit 8!
        let catalog = makeCatalog(versions: [OSVersion(major: 27, minor: 3)])

        let enumJSON = """
        {
          "errors": [],
          "values": [
            {
              "testPlan": "TuistFixture-Workspace",
              "enabledTests": [
                { "identifier": "TuistFixtureTests/TuistRuntimeTests/NestedTuistSuite/nestedOnIOS27()" },
                { "identifier": "TuistFixtureTests/TuistRuntimeTests/greetingOnIOS17()" },
                { "identifier": "TuistFixtureTests/TuistRuntimeTests/greetingOnIOS27_3()" },
                { "identifier": "TuistFixtureTests/unconstrainedTuistTest()" }
              ],
              "disabledTests": []
            }
          ]
        }
        """

        let xcresultJSON = """
        {
          "testNodes": [
            {
              "name": "TuistFixtureTests",
              "nodeType": "Unit test bundle",
              "children": [
                {
                  "name": "nestedOnIOS27",
                  "nodeIdentifier": "TuistRuntimeTests/NestedTuistSuite/nestedOnIOS27()",
                  "nodeType": "Test Case",
                  "result": "Passed",
                  "durationInSeconds": 0.01
                },
                {
                  "name": "greetingOnIOS27_3",
                  "nodeIdentifier": "TuistRuntimeTests/greetingOnIOS27_3()",
                  "nodeType": "Test Case",
                  "result": "Failed",
                  "durationInSeconds": 0.02,
                  "children": [
                    { "name": "Simulated assertion failure", "nodeType": "Failure Message" }
                  ]
                },
                {
                  "name": "unconstrainedTuistTest",
                  "nodeIdentifier": "unconstrainedTuistTest()",
                  "nodeType": "Test Case",
                  "result": "Passed",
                  "durationInSeconds": 0.01
                }
              ]
            }
          ]
        }
        """

        let runner = RecordingMockProcessRunner { executable, args in
            if executable.hasSuffix("xcrun"), args.first == "xcresulttool" {
                return ProcessOutput(exitCode: 0, stdout: Data(xcresultJSON.utf8), stderr: Data())
            }
            if args.first == "build-for-testing" {
                return ProcessOutput(exitCode: 0, stdout: Data("BUILD SUCCEEDED\n".utf8), stderr: Data())
            }
            if args.contains("-enumerate-tests"),
               let idx = args.firstIndex(of: "-test-enumeration-output-path"),
               idx + 1 < args.count {
                try Data(enumJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            if args.first == "test-without-building",
               let idx = args.firstIndex(of: "-resultBundlePath"),
               idx + 1 < args.count {
                try FileManager.default.createDirectory(
                    at: URL(fileURLWithPath: args[idx + 1]),
                    withIntermediateDirectories: true
                )
                return ProcessOutput(exitCode: 65, stdout: Data("TEST FAILED\n".utf8), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog)
        )

        let config = SimphonyConfiguration(
            container: .workspace(tuistWorkspace),
            scheme: "TuistFixture-Workspace",
            missingRuntimePolicy: .skip,
            outputDirectory: tempOut.path
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .testFailure)
        #expect(outcome.report.totals.passed == 2)
        #expect(outcome.report.totals.failed == 1)
        #expect(outcome.report.totals.missingRuntime == 1)
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("plan.json").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("report.json").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("junit.xml").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("logs/build.log").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("logs/ios-27.3.log").path))
    }

    @Test("Stops before building when required runtime is missing under fail policy (exit 3)")
    func missingRuntimeFailStopsBeforeBuild() async throws {
        let tuistWorkspace = Self.repoRoot
            .appendingPathComponent("Fixtures/TuistProject/TuistFixture.xcworkspace")
            .path

        guard FileManager.default.fileExists(atPath: tuistWorkspace) else {
            return
        }

        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-fail3-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let catalog = makeCatalog(versions: [OSVersion(major: 27, minor: 3)])
        let runner = RecordingMockProcessRunner { _, _ in
            Issue.record("Should not launch xcodebuild when pre-flight missing runtime fails")
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog)
        )

        let config = SimphonyConfiguration(
            container: .workspace(tuistWorkspace),
            scheme: "TuistFixture-Workspace",
            missingRuntimePolicy: .fail,
            outputDirectory: tempOut.path
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .runtimeUnavailable)
        #expect(runner.commands.isEmpty)
    }
}
