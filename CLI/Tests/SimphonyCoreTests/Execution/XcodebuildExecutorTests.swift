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

private struct StaticDestinationProvider: SchemeDestinationProviding {
    let eligibility: SchemeDestinationEligibility?
    func eligibleDestinations(
        container: ProjectContainer,
        scheme: String,
        configuration: String
    ) async throws -> SchemeDestinationEligibility? {
        eligibility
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

    private static var poc1ProjectPath: String {
        repoRoot
            .appendingPathComponent("Fixtures/XcodeProject/PoC1Fixture.xcodeproj")
            .path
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

    @Test("Executes build once, enumerates once, runs parallel groups with isolated paths, writes reports, and surfaces warnings")
    func endToEndMockedParallelExecution() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-parallel-\(UUID().uuidString)", isDirectory: true)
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
                { "identifier": "PoC1FixtureExtraTests/LegacySnapshotTestCase" }
              ],
              "disabledTests": []
            }
          ]
        }
        """

        let ios17ResultJSON = """
        {
          "testNodes": [
            {
              "name": "PoC1FixtureExtraTests",
              "nodeType": "Unit test bundle",
              "children": [
                {
                  "name": "secondTargetIOS17",
                  "nodeIdentifier": "ExtraTargetTests/secondTargetIOS17()",
                  "nodeType": "Test Case",
                  "result": "Passed",
                  "durationInSeconds": 0.015
                }
              ]
            }
          ]
        }
        """

        let ios27ResultJSON = """
        {
          "testNodes": [
            {
              "name": "PoC1FixtureExtraTests",
              "nodeType": "Unit test bundle",
              "children": [
                {
                  "name": "secondTargetIOS27_3",
                  "nodeIdentifier": "ExtraTargetTests/secondTargetIOS27_3()",
                  "nodeType": "Test Case",
                  "result": "Passed",
                  "durationInSeconds": 0.025
                }
              ]
            }
          ]
        }
        """

        let runner = RecordingMockProcessRunner { executable, args in
            if executable.hasSuffix("xcrun"), args.starts(with: ["xcresulttool", "merge"]),
               let outIdx = args.firstIndex(of: "--output-path"), outIdx + 1 < args.count {
                try FileManager.default.createDirectory(atPath: args[outIdx + 1], withIntermediateDirectories: true)
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            if executable.hasSuffix("xcrun"), args.first == "xcresulttool" {
                let path = args.last ?? ""
                let json = path.contains("ios-17.0") ? ios17ResultJSON : ios27ResultJSON
                return ProcessOutput(exitCode: 0, stdout: Data(json.utf8), stderr: Data())
            }
            if args.first == "build-for-testing" {
                if let ddIdx = args.firstIndex(of: "-derivedDataPath"), ddIdx + 1 < args.count {
                    let productsDir = URL(fileURLWithPath: args[ddIdx + 1]).appendingPathComponent("Build/Products", isDirectory: true)
                    try FileManager.default.createDirectory(at: productsDir, withIntermediateDirectories: true)
                }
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
                return ProcessOutput(exitCode: 0, stdout: Data("TEST SUCCEEDED\n".utf8), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(
                eligibility: SchemeDestinationEligibility(compatibleSimulatorUDIDs: ["UDID-17-0", "UDID-27-3"])
            )
        )

        // Selecting PoC1FixtureExtraTests must ignore the intentional empty-intersection errors in PoC1FixtureTests (#02)
        // and execute both runtimes in parallel with isolated DerivedData directories (#05).
        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            parallelism: 2,
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .success)
        #expect(outcome.plan.validationMode == .validated)
        #expect(outcome.report.totals.passed == 2)
        #expect(outcome.report.totals.failed == 0)
        #expect(outcome.report.runtimes.count == 2)

        // Non-Swift-Testing XCTest entry must be surfaced as a report warning (#11).
        #expect(outcome.report.warnings.count == 1)
        let firstWarning = try #require(outcome.report.warnings.first)
        #expect(firstWarning.contains("LegacySnapshotTestCase"))
        let console = ConsoleReportFormatter().format(outcome.report, outputDirectory: tempOut.path)
        #expect(console.contains("Warnings (1):"))
        #expect(console.contains("LegacySnapshotTestCase"))

        let xcodebuildCommands = runner.commands.filter { $0.first?.hasSuffix("xcodebuild") == true }
        let buildCommands = xcodebuildCommands.filter { $0.contains("build-for-testing") }
        let enumCommands = xcodebuildCommands.filter { $0.contains("-enumerate-tests") }
        let testRunCommands = xcodebuildCommands.filter {
            $0.contains("test-without-building") && !$0.contains("-enumerate-tests")
        }

        #expect(buildCommands.count == 1)
        #expect(enumCommands.count == 1)
        #expect(testRunCommands.count == 2)

        let derivedDataPaths = Set(
            testRunCommands.compactMap { args -> String? in
                guard let idx = args.firstIndex(of: "-derivedDataPath"), idx + 1 < args.count else {
                    return nil
                }
                return args[idx + 1]
            }
        )
        #expect(derivedDataPaths.count == 2)

        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("plan.json").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("report.json").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("junit.xml").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("logs/build.log").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("logs/ios-17.0.log").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("logs/ios-27.3.log").path))

        // Re-running into the same non-empty output directory must atomically overwrite existing report.json and junit.xml (#4).
        let secondOutcome = try await executor.execute(configuration: config)
        #expect(secondOutcome.exitCode == .success)
        let persistedReport = try JSONDecoder().decode(
            SimphonyReport.self,
            from: Data(contentsOf: tempOut.appendingPathComponent("report.json"))
        )
        #expect(persistedReport.exitCode == 0)
        #expect(persistedReport.totals.passed == 2)
    }

    @Test("Consults authoritative -enumerate-tests inventory before aborting on excluded discovery errors or missing runtimes")
    func consultsAuthoritativeInventoryBeforeAborting() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-auth-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        // Only iOS 27.3 is installed (iOS 17 is MISSING!), AND PoC1FixtureTests has 2 static empty-intersection errors.
        // Authoritative enumeration returns only secondTargetIOS27_3() (simulating an Xcode Test Plan or #if excluding the rest).
        let catalog = makeCatalog(versions: [OSVersion(major: 27, minor: 3)])

        let enumJSON = """
        {
          "errors": [],
          "values": [
            {
              "testPlan": "FilteredPlan",
              "enabledTests": [
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
              ],
              "disabledTests": [
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS17()" },
                { "identifier": "PoC1FixtureTests/OuterNavigationSuite/InnerIOS27Suite/emptyIntersectionWithInnerSuite()" },
                { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/disjointTraitsOnSameTest()" }
              ]
            }
          ]
        }
        """

        let xcresultJSON = """
        {
          "testNodes": [
            {
              "name": "PoC1FixtureExtraTests",
              "nodeType": "Unit test bundle",
              "children": [
                {
                  "name": "secondTargetIOS27_3",
                  "nodeIdentifier": "ExtraTargetTests/secondTargetIOS27_3()",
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
                return ProcessOutput(exitCode: 0, stdout: Data("TEST SUCCEEDED\n".utf8), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(
                eligibility: SchemeDestinationEligibility(compatibleSimulatorUDIDs: ["UDID-27-3"])
            )
        )

        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            missingRuntimePolicy: .fail,
            outputDirectory: tempOut.path
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .success)
        #expect(outcome.plan.validationMode == .validated)
        #expect(!outcome.plan.hasDiscoveryErrors)
        #expect(!outcome.plan.hasMissingRuntimes)
        #expect(outcome.report.totals.passed == 1)
    }

    @Test("Stops with discovery failure (exit 6) after authoritative validation when enabled tests have empty intersections")
    func stopsAfterValidationOnDiscoveryErrors() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-disc6-\(UUID().uuidString)", isDirectory: true)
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
                { "identifier": "PoC1FixtureTests/OuterNavigationSuite/InnerIOS27Suite/emptyIntersectionWithInnerSuite()" }
              ],
              "disabledTests": []
            }
          ]
        }
        """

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
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )

        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            outputDirectory: tempOut.path
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .discoveryFailure)
        #expect(outcome.plan.validationMode == .validated)
        let testRuns = runner.commands.filter {
            $0.contains("test-without-building") && !$0.contains("-enumerate-tests")
        }
        #expect(testRuns.isEmpty)
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("plan.json").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("report.json").path))
    }

    @Test("Continues across runtimes on test failure and prioritizes exit 1 over exit 8 (incomplete coverage)")
    func assertionFailureContinuesAndBeatsIncompleteCoverage() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-fail18-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        // Only iOS 27.3 is installed (iOS 17 is MISSING!), policy is `skip` -> incomplete coverage (exit 8).
        // Meanwhile, the iOS 27.3 test FAILS -> test failure (exit 1) MUST beat exit 8!
        let catalog = makeCatalog(versions: [OSVersion(major: 27, minor: 3)])

        let enumJSON = """
        {
          "errors": [],
          "values": [
            {
              "testPlan": "PoC1FixtureTests",
              "enabledTests": [
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS17()" },
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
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
              "name": "PoC1FixtureExtraTests",
              "nodeType": "Unit test bundle",
              "children": [
                {
                  "name": "secondTargetIOS27_3",
                  "nodeIdentifier": "ExtraTargetTests/secondTargetIOS27_3()",
                  "nodeType": "Test Case",
                  "result": "Failed",
                  "durationInSeconds": 0.02,
                  "children": [
                    { "name": "Simulated assertion failure", "nodeType": "Failure Message" }
                  ]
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
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )

        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            missingRuntimePolicy: .skip,
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .testFailure)
        #expect(outcome.report.totals.failed == 1)
        #expect(outcome.report.totals.missingRuntime == 1)
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("plan.json").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("report.json").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("junit.xml").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("logs/build.log").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("logs/ios-27.3.log").path))
    }

    @Test("Stops before running tests when an enabled test requires a missing runtime under fail policy (exit 3)")
    func missingRuntimeFailStopsAfterValidation() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-fail3-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let catalog = makeCatalog(versions: [OSVersion(major: 27, minor: 3)])
        let enumJSON = """
        {
          "errors": [],
          "values": [
            {
              "testPlan": "PoC1FixtureTests",
              "enabledTests": [
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS17()" },
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
              ],
              "disabledTests": []
            }
          ]
        }
        """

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
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )

        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            missingRuntimePolicy: .fail,
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .runtimeUnavailable)
        #expect(outcome.plan.validationMode == .validated)
        let testRuns = runner.commands.filter {
            $0.contains("test-without-building") && !$0.contains("-enumerate-tests")
        }
        #expect(testRuns.isEmpty)
    }

    @Test("Reconciles duplicate xcresult IDs without trapping and surfaces unexpected executed tests")
    func reconcilesDuplicateAndUnexpectedXCResultCases() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-reconcile-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let catalog = makeCatalog(versions: [OSVersion(major: 27, minor: 3)])

        let enumJSON = """
        {
          "errors": [],
          "values": [
            {
              "testPlan": "PoC1FixtureTests",
              "enabledTests": [
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
              ],
              "disabledTests": []
            }
          ]
        }
        """

        // Two duplicate entries for the scheduled test (Passed + Failed) AND one unexpected extra test.
        let xcresultJSON = """
        {
          "testNodes": [
            {
              "name": "PoC1FixtureExtraTests",
              "nodeType": "Unit test bundle",
              "children": [
                {
                  "name": "secondTargetIOS27_3",
                  "nodeIdentifier": "ExtraTargetTests/secondTargetIOS27_3()",
                  "nodeType": "Test Case",
                  "result": "Passed",
                  "durationInSeconds": 0.10
                },
                {
                  "name": "secondTargetIOS27_3",
                  "nodeIdentifier": "ExtraTargetTests/secondTargetIOS27_3()",
                  "nodeType": "Test Case",
                  "result": "Failed",
                  "durationInSeconds": 0.20,
                  "children": [
                    { "name": "Second repetition failed", "nodeType": "Failure Message" }
                  ]
                },
                {
                  "name": "unexpectedExtraTest",
                  "nodeIdentifier": "ExtraTargetTests/unexpectedExtraTest()",
                  "nodeType": "Test Case",
                  "result": "Passed",
                  "durationInSeconds": 0.05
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
                return ProcessOutput(exitCode: 65, stdout: Data(), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )

        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .testFailure)
        #expect(outcome.report.totals.failed == 1)
        #expect(outcome.report.totals.passed == 1)

        let scheduledRecord = try #require(
            outcome.report.tests.first { $0.identifier == "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
        )
        #expect(scheduledRecord.status == .failed)
        #expect(abs(scheduledRecord.durationSeconds - 0.30) < 0.001)
        #expect(scheduledRecord.diagnostics == ["Second repetition failed"])

        let unexpectedRecord = try #require(
            outcome.report.tests.first { $0.identifier == "PoC1FixtureExtraTests/ExtraTargetTests/unexpectedExtraTest()" }
        )
        #expect(unexpectedRecord.status == .passed)
        #expect(unexpectedRecord.requestedConstraints == ["unexpected"])

        #expect(outcome.report.warnings.contains { $0.contains("Duplicate xcresult entries") })
        #expect(outcome.report.warnings.contains { $0.contains("Unexpected test") })
    }

    @Test("Fails scheduled test skipped by Simphony .runtime(...) while allowing deliberate skips")
    func reconcilesSimphonyRuntimeSkipVsDeliberateSkip() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-skip-\(UUID().uuidString)", isDirectory: true)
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
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
              ],
              "disabledTests": []
            }
          ]
        }
        """

        // On iOS 17.0: deliberate skip (.disabled) -> stays .skipped.
        // On iOS 27.3: skipped by Simphony RuntimeConstraint -> MUST become executionError (exit 5)!
        let ios17SkipJSON = """
        {
          "testNodes": [
            {
              "name": "PoC1FixtureExtraTests",
              "nodeType": "Unit test bundle",
              "children": [
                {
                  "name": "secondTargetIOS17",
                  "nodeIdentifier": "ExtraTargetTests/secondTargetIOS17()",
                  "nodeType": "Test Case",
                  "result": "Skipped",
                  "durationInSeconds": 0.0,
                  "children": [
                    { "name": "Temporarily disabled in CI", "nodeType": "Skip Message" }
                  ]
                }
              ]
            }
          ]
        }
        """

        let ios27SimphonySkipJSON = """
        {
          "testNodes": [
            {
              "name": "PoC1FixtureExtraTests",
              "nodeType": "Unit test bundle",
              "children": [
                {
                  "name": "secondTargetIOS27_3",
                  "nodeIdentifier": "ExtraTargetTests/secondTargetIOS27_3()",
                  "nodeType": "Test Case",
                  "result": "Skipped",
                  "durationInSeconds": 0.0,
                  "children": [
                    { "name": "Requires runtime [iOS 18] (current: iOS 27.3.0)", "nodeType": "Skip Message" }
                  ]
                }
              ]
            }
          ]
        }
        """

        let runner = RecordingMockProcessRunner { executable, args in
            if executable.hasSuffix("xcrun"), args.first == "xcresulttool" {
                let path = args.last ?? ""
                let json = path.contains("ios-17.0") ? ios17SkipJSON : ios27SimphonySkipJSON
                return ProcessOutput(exitCode: 0, stdout: Data(json.utf8), stderr: Data())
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
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )

        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .executionFailure)
        #expect(outcome.report.totals.skipped == 1)
        #expect(outcome.report.totals.executionError == 1)
        #expect(outcome.report.errors.contains { $0.contains("skipped by Simphony .runtime(...)") })
    }

    @Test("Avoids rebuilding primary destination under reuseBuild=false and re-enumerates rebuilt destination")
    func noReuseBuildAvoidsPrimaryRebuildAndReEnumerates() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-noreuse-\(UUID().uuidString)", isDirectory: true)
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
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
              ],
              "disabledTests": []
            }
          ]
        }
        """

        let ios17ResultJSON = """
        {
          "testNodes": [
            {
              "name": "PoC1FixtureExtraTests",
              "nodeType": "Unit test bundle",
              "children": [
                {
                  "name": "secondTargetIOS17",
                  "nodeIdentifier": "ExtraTargetTests/secondTargetIOS17()",
                  "nodeType": "Test Case",
                  "result": "Passed",
                  "durationInSeconds": 0.01
                }
              ]
            }
          ]
        }
        """

        let ios27ResultJSON = """
        {
          "testNodes": [
            {
              "name": "PoC1FixtureExtraTests",
              "nodeType": "Unit test bundle",
              "children": [
                {
                  "name": "secondTargetIOS27_3",
                  "nodeIdentifier": "ExtraTargetTests/secondTargetIOS27_3()",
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
            if executable.hasSuffix("xcrun"), args.starts(with: ["xcresulttool", "merge"]),
               let outIdx = args.firstIndex(of: "--output-path"), outIdx + 1 < args.count {
                try FileManager.default.createDirectory(atPath: args[outIdx + 1], withIntermediateDirectories: true)
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            if executable.hasSuffix("xcrun"), args.first == "xcresulttool" {
                let path = args.last ?? ""
                let json = path.contains("ios-17.0") ? ios17ResultJSON : ios27ResultJSON
                return ProcessOutput(exitCode: 0, stdout: Data(json.utf8), stderr: Data())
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
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )

        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            reuseBuild: false,
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .success)

        let buildCommands = runner.commands.filter { $0.contains("build-for-testing") }
        let enumCommands = runner.commands.filter { $0.contains("-enumerate-tests") }
        // Primary destination (iOS 27.3) built once + secondary destination (iOS 17.0) built once = 2 builds (NOT 3).
        #expect(buildCommands.count == 2)
        // Initial enumeration on primary + re-enumeration after rebuilding iOS 17.0 = 2 enumerations.
        #expect(enumCommands.count == 2)

        // Every xcodebuild step must reuse the packages cloned by build-for-testing instead of resolving them again.
        let xcodebuildCommands = runner.commands.filter { $0.contains("build-for-testing") || $0.contains("test-without-building") }
        #expect(xcodebuildCommands.count == 6)
        let packageDirs = xcodebuildCommands.map { cmd -> String? in
            cmd.firstIndex(of: "-clonedSourcePackagesDirPath").map { cmd[$0 + 1] }
        }
        #expect(!packageDirs.contains(nil))
        #expect(Set(packageDirs).count == 1)
    }

    @Test("Rejects concurrent invocation on the same output directory via exclusive lock")
    func rejectsConcurrentRunOnLockedOutputDirectory() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-lock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempOut, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let heldLock = try OutputDirectoryLock.acquire(in: tempOut)
        defer { heldLock.release() }

        let executor = XcodebuildExecutor(
            processRunner: RecordingMockProcessRunner { _, _ in
                ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            },
            catalogProvider: StaticCatalogProvider(catalog: makeCatalog(versions: [OSVersion(major: 27, minor: 3)])),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )

        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests"]
        )

        await #expect(throws: OutputDirectoryLockError.alreadyLocked(directory: tempOut.standardizedFileURL.path)) {
            try await executor.execute(configuration: config)
        }
    }

    @Test("Keeps report.json exit code consistent and preserves error precedence when junit.xml write fails")
    func transactionalReportWritingPreservesPrecedenceAndConsistency() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-tx-\(UUID().uuidString)", isDirectory: true)
        // Create junit.xml as a directory so writing junit.xml deterministically fails.
        try FileManager.default.createDirectory(
            at: tempOut.appendingPathComponent("junit.xml", isDirectory: true),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: tempOut) }

        // Only iOS 27.3 installed -> missing iOS 17 under fail policy -> exit 3 MUST win over exit 7 (reporting failure)!
        let catalog = makeCatalog(versions: [OSVersion(major: 27, minor: 3)])
        let enumJSON = """
        {
          "errors": [],
          "values": [
            {
              "testPlan": "PoC1FixtureTests",
              "enabledTests": [
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS17()" },
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
              ],
              "disabledTests": []
            }
          ]
        }
        """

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
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )

        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            missingRuntimePolicy: .fail,
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests"]
        )

        let outcome = try await executor.execute(configuration: config)
        // Precedence: 3 (runtimeUnavailable) > 7 (reportingFailure), NOT generic 5!
        #expect(outcome.exitCode == .runtimeUnavailable)
        #expect(outcome.report.errors.contains { $0.contains("Failed to write reports") })

        let persistedData = try Data(contentsOf: tempOut.appendingPathComponent("report.json"))
        let persistedReport = try JSONDecoder().decode(SimphonyReport.self, from: persistedData)
        #expect(persistedReport.exitCode == SimphonyExitCode.runtimeUnavailable.rawValue)
        #expect(persistedReport.errors == outcome.report.errors)
    }

    @Test("Cancelling SystemProcessRunner terminates running subprocess and throws CancellationError")
    func cancellingProcessRunnerTerminatesChildProcess() async throws {
        // Test delayed cancellation and tight race-window cancellations (1ms..20ms) to ensure no launch/cancel race.
        for delayMs in [100, 1, 5, 10, 20] {
            let start = Date()
            let task = Task {
                try await SystemProcessRunner().run(executable: "/bin/sleep", arguments: ["30"])
            }

            try await Task.sleep(for: .milliseconds(delayMs))
            task.cancel()

            await #expect(throws: CancellationError.self) {
                _ = try await task.value
            }

            let elapsed = Date().timeIntervalSince(start)
            #expect(elapsed < 5.0)
        }
    }

    @Test("Executes with --coverage: passes -enableCodeCoverage YES, cleans stale artifacts, merges xcresults, and writes coverage outputs")
    func endToEndMockedCoverageExecution() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-cov-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        // Seed stale artifacts from a previous run to verify cleanup.
        let staleXCResult = tempOut.appendingPathComponent("xcresults/ios-16.0.xcresult", isDirectory: true)
        let staleCovFile = tempOut.appendingPathComponent("coverage/stale.json")
        try FileManager.default.createDirectory(at: staleXCResult, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staleCovFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: staleCovFile)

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
                { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
              ],
              "disabledTests": []
            }
          ]
        }
        """

        let ios17TestsJSON = """
        {
          "testNodes": [{
            "name": "PoC1FixtureExtraTests",
            "nodeType": "Unit test bundle",
            "children": [{
              "name": "secondTargetIOS17",
              "nodeIdentifier": "ExtraTargetTests/secondTargetIOS17()",
              "nodeType": "Test Case",
              "result": "Passed",
              "durationInSeconds": 0.01
            }]
          }]
        }
        """

        let ios27TestsJSON = """
        {
          "testNodes": [{
            "name": "PoC1FixtureExtraTests",
            "nodeType": "Unit test bundle",
            "children": [{
              "name": "secondTargetIOS27_3",
              "nodeIdentifier": "ExtraTargetTests/secondTargetIOS27_3()",
              "nodeType": "Test Case",
              "result": "Passed",
              "durationInSeconds": 0.02
            }]
          }]
        }
        """

        let ios17Archive = """
        {
          "/repo/Sources/Kit/Feature.swift": [
            {"line": 1, "isExecutable": true, "executionCount": 1},
            {"line": 2, "isExecutable": true, "executionCount": 1},
            {"line": 3, "isExecutable": true, "executionCount": 0},
            {"line": 4, "isExecutable": true, "executionCount": 0}
          ]
        }
        """

        let ios27Archive = """
        {
          "/repo/Sources/Kit/Feature.swift": [
            {"line": 1, "isExecutable": true, "executionCount": 2},
            {"line": 2, "isExecutable": true, "executionCount": 0},
            {"line": 3, "isExecutable": true, "executionCount": 1},
            {"line": 4, "isExecutable": true, "executionCount": 0}
          ]
        }
        """

        let reportMappingJSON = """
        {
          "targets": [
            {"name": "FeatureKit.framework", "files": [{"path": "/repo/Sources/Kit/Feature.swift"}]}
          ]
        }
        """

        let runner = RecordingMockProcessRunner { executable, args in
            if executable.hasSuffix("xcrun") {
                if args.starts(with: ["xcresulttool", "merge"]),
                   let outIdx = args.firstIndex(of: "--output-path"), outIdx + 1 < args.count {
                    try FileManager.default.createDirectory(atPath: args[outIdx + 1], withIntermediateDirectories: true)
                    return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
                }
                if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                    return ProcessOutput(
                        exitCode: 0,
                        stdout: Data(#"{"hasCoverage":true,"hasTestResults":true,"hasDiagnostics":true}"#.utf8),
                        stderr: Data()
                    )
                }
                if args.starts(with: ["xcresulttool", "get", "test-results"]) {
                    let path = args.last ?? ""
                    let payload = path.contains("17.0") ? ios17TestsJSON : ios27TestsJSON
                    return ProcessOutput(exitCode: 0, stdout: Data(payload.utf8), stderr: Data())
                }
                if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                    let path = args.last ?? ""
                    let payload = path.contains("17.0") ? ios17Archive : ios27Archive
                    return ProcessOutput(exitCode: 0, stdout: Data(payload.utf8), stderr: Data())
                }
                if args.starts(with: ["xccov", "view", "--report", "--json"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(reportMappingJSON.utf8), stderr: Data())
                }
            }

            if args.contains("-enumerate-tests"),
               let idx = args.firstIndex(of: "-test-enumeration-output-path"), idx + 1 < args.count {
                try Data(enumJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }

            if args.contains("test-without-building"),
               let idx = args.firstIndex(of: "-resultBundlePath"), idx + 1 < args.count {
                try FileManager.default.createDirectory(atPath: args[idx + 1], withIntermediateDirectories: true)
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }

            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )

        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            sourcePackagesPath: "/simphony-test/spm-cache",
            coverage: CoverageConfiguration(enabled: true, formats: [.json, .cobertura]),
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .success)

        // A configured package directory replaces the per-run one in every xcodebuild step.
        let packageCommands = runner.commands.filter { $0.contains("build-for-testing") || $0.contains("test-without-building") }
        #expect(packageCommands.count == 4)
        for cmd in packageCommands {
            let idx = try #require(cmd.firstIndex(of: "-clonedSourcePackagesDirPath"))
            #expect(cmd[idx + 1] == "/simphony-test/spm-cache")
            // Only build-for-testing may fetch packages; later steps reuse its checkouts.
            #expect(cmd.contains("-skipPackageUpdates") == !cmd.contains("build-for-testing"))
        }

        // Verify stale artifacts were cleaned.
        #expect(!FileManager.default.fileExists(atPath: staleXCResult.path))
        #expect(!FileManager.default.fileExists(atPath: staleCovFile.path))

        // Verify -enableCodeCoverage YES was passed to build-for-testing and both test-without-building calls.
        let buildCommands = runner.commands.filter { $0.contains("build-for-testing") }
        #expect(buildCommands.count == 1)
        #expect(buildCommands[0].contains("-enableCodeCoverage"))

        let testCommands = runner.commands.filter { $0.contains("test-without-building") && !$0.contains("-enumerate-tests") }
        #expect(testCommands.count == 2)
        for cmd in testCommands {
            #expect(cmd.contains("-enableCodeCoverage"))
        }

        // Verify combined.xcresult was merged and persisted.
        let combinedXCResult = try #require(outcome.report.combinedXCResultPath)
        #expect(combinedXCResult.hasSuffix("xcresults/combined.xcresult"))
        #expect(FileManager.default.fileExists(atPath: combinedXCResult))

        // Verify combined coverage summary and written artifacts (3/4 = 75%, NOT 50% average!).
        let covSummary = try #require(outcome.report.coverage)
        #expect(covSummary.isPartial == false)
        #expect(covSummary.coveredLines == 3)
        #expect(covSummary.executableLines == 4)
        #expect(abs(covSummary.lineCoverage - 0.75) < 0.0001)

        let combinedJSONURL = tempOut.appendingPathComponent("coverage/combined.json")
        let coberturaURL = tempOut.appendingPathComponent("coverage/cobertura.xml")
        let ios17JSONURL = tempOut.appendingPathComponent("coverage/runtimes/ios-17.0.json")
        let ios27JSONURL = tempOut.appendingPathComponent("coverage/runtimes/ios-27.3.json")

        #expect(FileManager.default.fileExists(atPath: combinedJSONURL.path))
        #expect(FileManager.default.fileExists(atPath: coberturaURL.path))
        #expect(FileManager.default.fileExists(atPath: ios17JSONURL.path))
        #expect(FileManager.default.fileExists(atPath: ios27JSONURL.path))

        let decodedCombined = try JSONDecoder().decode(CombinedCoverageReport.self, from: Data(contentsOf: combinedJSONURL))
        #expect(decodedCombined.coveredLines == 3)
        #expect(decodedCombined.executableLines == 4)

        let xmlContent = try String(contentsOf: coberturaURL, encoding: .utf8)
        #expect(xmlContent.contains(#"lines-covered="3" lines-valid="4""#))
        #expect(xmlContent.contains(#"<line number="1" hits="3" branch="false"/>"#))
    }

    @Test("Returns reportingFailure (exit 7) when executed runtime lacks coverage while preserving valid runtime coverage")
    func missingCoverageOnExecutedRuntimeReturnsExit7AndPreservesValidArchive() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-cov-missing-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let catalog = makeCatalog(versions: [
            OSVersion(major: 17, minor: 0),
            OSVersion(major: 27, minor: 3),
        ])

        let enumJSON = """
        {
          "errors": [],
          "values": [{
            "testPlan": "PoC1FixtureTests",
            "enabledTests": [
              { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS17()" },
              { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
            ],
            "disabledTests": []
          }]
        }
        """

        let ios17Archive = """
        {
          "/repo/Sources/Kit/Feature.swift": [
            {"line": 1, "isExecutable": true, "executionCount": 1},
            {"line": 2, "isExecutable": true, "executionCount": 0}
          ]
        }
        """

        let runner = RecordingMockProcessRunner { executable, args in
            if executable.hasSuffix("xcrun") {
                if args.starts(with: ["xcresulttool", "merge"]),
                   let outIdx = args.firstIndex(of: "--output-path"), outIdx + 1 < args.count {
                    try FileManager.default.createDirectory(atPath: args[outIdx + 1], withIntermediateDirectories: true)
                    return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
                }
                if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                    let hasCov = (args.last ?? "").contains("17.0")
                    return ProcessOutput(exitCode: 0, stdout: Data(#"{"hasCoverage":\#(hasCov),"hasTestResults":true}"#.utf8), stderr: Data())
                }
                if args.starts(with: ["xcresulttool", "get", "test-results"]) {
                    let is17 = (args.last ?? "").contains("17.0")
                    let id = is17 ? "ExtraTargetTests/secondTargetIOS17()" : "ExtraTargetTests/secondTargetIOS27_3()"
                    let json = #"{"testNodes":[{"name":"PoC1FixtureExtraTests","nodeType":"Unit test bundle","children":[{"name":"t","nodeIdentifier":"\#(id)","nodeType":"Test Case","result":"Passed","durationInSeconds":0.01}]}]}"#
                    return ProcessOutput(exitCode: 0, stdout: Data(json.utf8), stderr: Data())
                }
                if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(ios17Archive.utf8), stderr: Data())
                }
                if args.starts(with: ["xccov", "view", "--report", "--json"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(#"{"targets":[]}"#.utf8), stderr: Data())
                }
            }
            if args.contains("-enumerate-tests"),
               let idx = args.firstIndex(of: "-test-enumeration-output-path"), idx + 1 < args.count {
                try Data(enumJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            if args.contains("test-without-building"),
               let idx = args.firstIndex(of: "-resultBundlePath"), idx + 1 < args.count {
                try FileManager.default.createDirectory(atPath: args[idx + 1], withIntermediateDirectories: true)
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )
        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            coverage: CoverageConfiguration(enabled: true, formats: [.json, .cobertura]),
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .reportingFailure)
        let cov = try #require(outcome.report.coverage)
        #expect(cov.isPartial == true)
        #expect(cov.coveredLines == 1)
        #expect(cov.executableLines == 2)
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("coverage/runtimes/ios-17.0.json").path))
    }

    @Test("Preserves first runtime coverage when second runtime xccov extraction fails and returns exit 7")
    func secondRuntimeXccovFailurePreservesFirstRuntimeCoverage() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-cov-xccovfail-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let catalog = makeCatalog(versions: [
            OSVersion(major: 17, minor: 0),
            OSVersion(major: 27, minor: 3),
        ])

        let enumJSON = """
        {
          "errors": [],
          "values": [{
            "testPlan": "PoC1FixtureTests",
            "enabledTests": [
              { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS17()" },
              { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
            ],
            "disabledTests": []
          }]
        }
        """

        let ios17Archive = """
        {
          "/repo/Sources/Kit/Feature.swift": [
            {"line": 1, "isExecutable": true, "executionCount": 2},
            {"line": 2, "isExecutable": true, "executionCount": 1}
          ]
        }
        """

        let runner = RecordingMockProcessRunner { executable, args in
            if executable.hasSuffix("xcrun") {
                if args.starts(with: ["xcresulttool", "merge"]),
                   let outIdx = args.firstIndex(of: "--output-path"), outIdx + 1 < args.count {
                    try FileManager.default.createDirectory(atPath: args[outIdx + 1], withIntermediateDirectories: true)
                    return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
                }
                if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(#"{"hasCoverage":true,"hasTestResults":true}"#.utf8), stderr: Data())
                }
                if args.starts(with: ["xcresulttool", "get", "test-results"]) {
                    let is17 = (args.last ?? "").contains("17.0")
                    let id = is17 ? "ExtraTargetTests/secondTargetIOS17()" : "ExtraTargetTests/secondTargetIOS27_3()"
                    let json = #"{"testNodes":[{"name":"PoC1FixtureExtraTests","nodeType":"Unit test bundle","children":[{"name":"t","nodeIdentifier":"\#(id)","nodeType":"Test Case","result":"Passed","durationInSeconds":0.01}]}]}"#
                    return ProcessOutput(exitCode: 0, stdout: Data(json.utf8), stderr: Data())
                }
                if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                    if (args.last ?? "").contains("17.0") {
                        return ProcessOutput(exitCode: 0, stdout: Data(ios17Archive.utf8), stderr: Data())
                    }
                    return ProcessOutput(exitCode: 1, stdout: Data(), stderr: Data("corrupt coverage archive".utf8))
                }
                if args.starts(with: ["xccov", "view", "--report", "--json"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(#"{"targets":[]}"#.utf8), stderr: Data())
                }
            }
            if args.contains("-enumerate-tests"),
               let idx = args.firstIndex(of: "-test-enumeration-output-path"), idx + 1 < args.count {
                try Data(enumJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            if args.contains("test-without-building"),
               let idx = args.firstIndex(of: "-resultBundlePath"), idx + 1 < args.count {
                try FileManager.default.createDirectory(atPath: args[idx + 1], withIntermediateDirectories: true)
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )
        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            coverage: CoverageConfiguration(enabled: true, formats: [.json, .cobertura]),
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .reportingFailure)
        let cov = try #require(outcome.report.coverage)
        #expect(cov.isPartial == true)
        #expect(cov.coveredLines == 2)
        #expect(cov.executableLines == 2)
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("coverage/runtimes/ios-17.0.json").path))
    }

    @Test("Does not publish misleading 0/0 combined coverage files when all runtimes lack coverage")
    func allRuntimesMissingCoverageAvoidsZeroByZeroPublication() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-cov-allmissing-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let catalog = makeCatalog(versions: [
            OSVersion(major: 17, minor: 0),
            OSVersion(major: 27, minor: 3),
        ])

        let enumJSON = """
        {
          "errors": [],
          "values": [{
            "testPlan": "PoC1FixtureTests",
            "enabledTests": [
              { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS17()" },
              { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
            ],
            "disabledTests": []
          }]
        }
        """

        let runner = RecordingMockProcessRunner { executable, args in
            if executable.hasSuffix("xcrun") {
                if args.starts(with: ["xcresulttool", "merge"]),
                   let outIdx = args.firstIndex(of: "--output-path"), outIdx + 1 < args.count {
                    try FileManager.default.createDirectory(atPath: args[outIdx + 1], withIntermediateDirectories: true)
                    return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
                }
                if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(#"{"hasCoverage":false,"hasTestResults":true}"#.utf8), stderr: Data())
                }
                if args.starts(with: ["xcresulttool", "get", "test-results"]) {
                    let is17 = (args.last ?? "").contains("17.0")
                    let id = is17 ? "ExtraTargetTests/secondTargetIOS17()" : "ExtraTargetTests/secondTargetIOS27_3()"
                    let json = #"{"testNodes":[{"name":"PoC1FixtureExtraTests","nodeType":"Unit test bundle","children":[{"name":"t","nodeIdentifier":"\#(id)","nodeType":"Test Case","result":"Passed","durationInSeconds":0.01}]}]}"#
                    return ProcessOutput(exitCode: 0, stdout: Data(json.utf8), stderr: Data())
                }
            }
            if args.contains("-enumerate-tests"),
               let idx = args.firstIndex(of: "-test-enumeration-output-path"), idx + 1 < args.count {
                try Data(enumJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            if args.contains("test-without-building"),
               let idx = args.firstIndex(of: "-resultBundlePath"), idx + 1 < args.count {
                try FileManager.default.createDirectory(atPath: args[idx + 1], withIntermediateDirectories: true)
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )
        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            coverage: CoverageConfiguration(enabled: true, formats: [.json, .cobertura]),
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .reportingFailure)
        let cov = try #require(outcome.report.coverage)
        #expect(cov.isPartial == true)
        #expect(cov.combinedJSONPath == nil)
        #expect(cov.coberturaXMLPath == nil)
        #expect(!FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("coverage/combined.json").path))
        #expect(!FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("coverage/cobertura.xml").path))
    }

    @Test("Preserves exit 130 (interrupted) when cancelled during merge, content-availability, or xccov extraction")
    func cancellationDuringMergeAndCoveragePreservesExit130() async throws {
        enum CancelPhase: String, CaseIterable {
            case merge
            case contentAvailability
            case xccovArchive
            case xccovReport
        }

        let catalog = makeCatalog(versions: [
            OSVersion(major: 17, minor: 0),
            OSVersion(major: 27, minor: 3),
        ])

        let enumJSON = """
        {
          "errors": [],
          "values": [{
            "testPlan": "PoC1FixtureTests",
            "enabledTests": [
              { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS17()" },
              { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
            ],
            "disabledTests": []
          }]
        }
        """

        let sampleArchive = """
        { "/repo/Sources/A.swift": [{"line": 1, "isExecutable": true, "executionCount": 1}] }
        """

        for phase in CancelPhase.allCases {
            let tempOut = FileManager.default.temporaryDirectory
                .appendingPathComponent("simphony-cancel-\(phase.rawValue)-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tempOut) }

            let runner = RecordingMockProcessRunner { executable, args in
                if executable.hasSuffix("xcrun") {
                    if args.starts(with: ["xcresulttool", "merge"]) {
                        if phase == .merge {
                            throw CancellationError()
                        }
                        if let outIdx = args.firstIndex(of: "--output-path"), outIdx + 1 < args.count {
                            try FileManager.default.createDirectory(atPath: args[outIdx + 1], withIntermediateDirectories: true)
                        }
                        return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
                    }
                    if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                        if phase == .contentAvailability {
                            throw CancellationError()
                        }
                        return ProcessOutput(exitCode: 0, stdout: Data(#"{"hasCoverage":true,"hasTestResults":true}"#.utf8), stderr: Data())
                    }
                    if args.starts(with: ["xcresulttool", "get", "test-results"]) {
                        let is17 = (args.last ?? "").contains("17.0")
                        let id = is17 ? "ExtraTargetTests/secondTargetIOS17()" : "ExtraTargetTests/secondTargetIOS27_3()"
                        let json = #"{"testNodes":[{"name":"PoC1FixtureExtraTests","nodeType":"Unit test bundle","children":[{"name":"t","nodeIdentifier":"\#(id)","nodeType":"Test Case","result":"Passed","durationInSeconds":0.01}]}]}"#
                        return ProcessOutput(exitCode: 0, stdout: Data(json.utf8), stderr: Data())
                    }
                    if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                        if phase == .xccovArchive {
                            throw CancellationError()
                        }
                        return ProcessOutput(exitCode: 0, stdout: Data(sampleArchive.utf8), stderr: Data())
                    }
                    if args.starts(with: ["xccov", "view", "--report", "--json"]) {
                        if phase == .xccovReport {
                            throw CancellationError()
                        }
                        return ProcessOutput(exitCode: 0, stdout: Data(#"{"targets":[]}"#.utf8), stderr: Data())
                    }
                }
                if args.contains("-enumerate-tests"),
                   let idx = args.firstIndex(of: "-test-enumeration-output-path"), idx + 1 < args.count {
                    try Data(enumJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                    return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
                }
                if args.contains("test-without-building"),
                   let idx = args.firstIndex(of: "-resultBundlePath"), idx + 1 < args.count {
                    try FileManager.default.createDirectory(atPath: args[idx + 1], withIntermediateDirectories: true)
                    return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
                }
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }

            let executor = XcodebuildExecutor(
                processRunner: runner,
                catalogProvider: StaticCatalogProvider(catalog: catalog),
                destinationProvider: StaticDestinationProvider(eligibility: nil)
            )
            let config = SimphonyConfiguration(
                container: .project(Self.poc1ProjectPath),
                scheme: "PoC1FixtureTests",
                coverage: CoverageConfiguration(enabled: true, formats: [.json, .cobertura]),
                outputDirectory: tempOut.path,
                onlyTesting: ["PoC1FixtureExtraTests"]
            )

            let outcome = try await executor.execute(configuration: config)
            #expect(outcome.exitCode == .interrupted, "Expected exit 130 for cancellation during \(phase.rawValue)")
            let persisted = try JSONDecoder().decode(
                SimphonyReport.self,
                from: Data(contentsOf: tempOut.appendingPathComponent("report.json"))
            )
            #expect(persisted.exitCode == SimphonyExitCode.interrupted.rawValue)
        }
    }

    @Test("Marks coverage as partial when a scheduled test is missing from xcresult even though hasCoverage is true")
    func missingScheduledTestMarksCoveragePartial() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-cov-incomplete-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let catalog = makeCatalog(versions: [OSVersion(major: 27, minor: 3)])

        let enumJSON = """
        {
          "errors": [],
          "values": [{
            "testPlan": "PoC1FixtureTests",
            "enabledTests": [
              { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" },
              { "identifier": "PoC1FixtureTests/TopLevelRuntimeTests/unconstrainedRunsEverywhere()" }
            ],
            "disabledTests": []
          }]
        }
        """

        // Only 1 of 2 scheduled tests appears in xcresult -> executionError (exit 5), yet hasCoverage=true!
        let partialTestsJSON = """
        {
          "testNodes": [{
            "name": "PoC1FixtureExtraTests",
            "nodeType": "Unit test bundle",
            "children": [{
              "name": "secondTargetIOS27_3",
              "nodeIdentifier": "ExtraTargetTests/secondTargetIOS27_3()",
              "nodeType": "Test Case",
              "result": "Passed",
              "durationInSeconds": 0.01
            }]
          }]
        }
        """

        let archive = """
        { "/repo/Sources/Feature.swift": [{"line": 1, "isExecutable": true, "executionCount": 1}] }
        """

        let runner = RecordingMockProcessRunner { executable, args in
            if executable.hasSuffix("xcrun") {
                if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(#"{"hasCoverage":true,"hasTestResults":true}"#.utf8), stderr: Data())
                }
                if args.starts(with: ["xcresulttool", "get", "test-results"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(partialTestsJSON.utf8), stderr: Data())
                }
                if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(archive.utf8), stderr: Data())
                }
                if args.starts(with: ["xccov", "view", "--report", "--json"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(#"{"targets":[]}"#.utf8), stderr: Data())
                }
            }
            if args.contains("-enumerate-tests"),
               let idx = args.firstIndex(of: "-test-enumeration-output-path"), idx + 1 < args.count {
                try Data(enumJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            if args.contains("test-without-building"),
               let idx = args.firstIndex(of: "-resultBundlePath"), idx + 1 < args.count {
                try FileManager.default.createDirectory(atPath: args[idx + 1], withIntermediateDirectories: true)
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )
        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            coverage: CoverageConfiguration(enabled: true, formats: [.json, .cobertura]),
            outputDirectory: tempOut.path,
            onlyTesting: [
                "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()",
                "PoC1FixtureTests/TopLevelRuntimeTests/unconstrainedRunsEverywhere()",
            ]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .executionFailure)
        let cov = try #require(outcome.report.coverage)
        #expect(cov.isPartial == true)
        #expect(cov.coveredLines == 1)
    }

    @Test("Never advertises unpublished coverage paths in report.json when coverage publication fails")
    func failedCoveragePublicationNeverAdvertisesNonExistentPaths() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-cov-pubfail-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let catalog = makeCatalog(versions: [OSVersion(major: 27, minor: 3)])
        let enumJSON = """
        {
          "errors": [],
          "values": [{
            "testPlan": "PoC1FixtureTests",
            "enabledTests": [
              { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
            ],
            "disabledTests": []
          }]
        }
        """
        let testsJSON = """
        {
          "testNodes": [{
            "name": "PoC1FixtureExtraTests",
            "nodeType": "Unit test bundle",
            "children": [{
              "name": "secondTargetIOS27_3",
              "nodeIdentifier": "ExtraTargetTests/secondTargetIOS27_3()",
              "nodeType": "Test Case",
              "result": "Passed",
              "durationInSeconds": 0.01
            }]
          }]
        }
        """
        let archive = """
        { "/repo/Sources/Feature.swift": [{"line": 1, "isExecutable": true, "executionCount": 1}] }
        """

        let runner = RecordingMockProcessRunner { executable, args in
            if executable.hasSuffix("xcrun") {
                if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(#"{"hasCoverage":true,"hasTestResults":true}"#.utf8), stderr: Data())
                }
                if args.starts(with: ["xcresulttool", "get", "test-results"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(testsJSON.utf8), stderr: Data())
                }
                if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                    // Create `coverage/combined.json` as a directory right before publication to force a deterministic write failure.
                    let blocker = tempOut.appendingPathComponent("coverage/combined.json", isDirectory: true)
                    try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
                    return ProcessOutput(exitCode: 0, stdout: Data(archive.utf8), stderr: Data())
                }
                if args.starts(with: ["xccov", "view", "--report", "--json"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(#"{"targets":[]}"#.utf8), stderr: Data())
                }
            }
            if args.contains("-enumerate-tests"),
               let idx = args.firstIndex(of: "-test-enumeration-output-path"), idx + 1 < args.count {
                try Data(enumJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            if args.contains("test-without-building"),
               let idx = args.firstIndex(of: "-resultBundlePath"), idx + 1 < args.count {
                try FileManager.default.createDirectory(atPath: args[idx + 1], withIntermediateDirectories: true)
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )
        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            coverage: CoverageConfiguration(enabled: true, formats: [.json, .cobertura]),
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .reportingFailure)
        let cov = try #require(outcome.report.coverage)
        #expect(cov.combinedJSONPath == nil)
        #expect(cov.coberturaXMLPath == nil)
        #expect(cov.runtimes.allSatisfy { $0.reportPath == nil })

        let persisted = try JSONDecoder().decode(
            SimphonyReport.self,
            from: Data(contentsOf: tempOut.appendingPathComponent("report.json"))
        )
        #expect(persisted.exitCode == SimphonyExitCode.reportingFailure.rawValue)
        #expect(persisted.coverage?.combinedJSONPath == nil)
        #expect(persisted.coverage?.coberturaXMLPath == nil)
    }

    @Test("Fails closed with reportingFailure (exit 7) when stale output directory cannot be removed")
    func failClosedOnNonENOENTCleanupError() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-cleanupfail-\(UUID().uuidString)", isDirectory: true)
        let coverageDir = tempOut.appendingPathComponent("coverage", isDirectory: true)
        let staleFile = coverageDir.appendingPathComponent("stale.json")
        try FileManager.default.createDirectory(at: coverageDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: staleFile)

        // Make `coverage/` read-only so deleting its child fails with EACCES (non-ENOENT).
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: coverageDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: coverageDir.path)
            try? FileManager.default.removeItem(at: tempOut)
        }

        let catalog = makeCatalog(versions: [OSVersion(major: 27, minor: 3)])
        let runner = RecordingMockProcessRunner { _, _ in
            ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }
        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )
        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .reportingFailure)
        #expect(runner.commands.isEmpty)
        #expect(outcome.report.errors.contains { $0.contains("Failed to clean previous output artifacts") })
    }

    @Test("Preserves rebuild identity through failed group outcome when xcresult test parsing fails but coverage is readable")
    func failedGroupOutcomePreservesRebuildIdentityForCoverageNormalization() async throws {
        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-exec-failed-rebuild-cov-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let catalog = makeCatalog(versions: [
            OSVersion(major: 17, minor: 0),
            OSVersion(major: 27, minor: 3),
        ])

        let enumJSON = """
        {
          "errors": [],
          "values": [{
            "testPlan": "PoC1FixtureTests",
            "enabledTests": [
              { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS17()" },
              { "identifier": "PoC1FixtureExtraTests/ExtraTargetTests/secondTargetIOS27_3()" }
            ],
            "disabledTests": []
          }]
        }
        """

        let ios27TestsJSON = """
        {
          "testNodes": [{
            "name": "PoC1FixtureExtraTests",
            "nodeType": "Unit test bundle",
            "children": [{
              "name": "secondTargetIOS27_3",
              "nodeIdentifier": "ExtraTargetTests/secondTargetIOS27_3()",
              "nodeType": "Test Case",
              "result": "Passed",
              "durationInSeconds": 0.01
            }]
          }]
        }
        """

        let genPaths = OSAllocatedUnfairLock(initialState: [String: String]())

        let runner = RecordingMockProcessRunner { executable, args in
            if args.first == "build-for-testing",
               let ddIdx = args.firstIndex(of: "-derivedDataPath"), ddIdx + 1 < args.count {
                let ddURL = URL(fileURLWithPath: args[ddIdx + 1])
                let genFile = ddURL.appendingPathComponent("Build/Intermediates.noindex/Generated.swift")
                try FileManager.default.createDirectory(at: genFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("func generated() { _ = 1; _ = 2 }\n".utf8).write(to: genFile)
                let key = ddURL.lastPathComponent.contains("17.0") ? "17.0" : "27.3"
                genPaths.withLock { $0[key] = genFile.standardizedFileURL.path }
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            if executable.hasSuffix("xcrun") {
                if args.starts(with: ["xcresulttool", "merge"]),
                   let outIdx = args.firstIndex(of: "--output-path"), outIdx + 1 < args.count {
                    try FileManager.default.createDirectory(atPath: args[outIdx + 1], withIntermediateDirectories: true)
                    return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
                }
                if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(#"{"hasCoverage":true,"hasTestResults":true}"#.utf8), stderr: Data())
                }
                if args.starts(with: ["xcresulttool", "get", "test-results"]) {
                    if (args.last ?? "").contains("17.0") {
                        // Simulate unreadable test results JSON while coverage remains readable.
                        return ProcessOutput(exitCode: 1, stdout: Data(), stderr: Data("corrupt test-results".utf8))
                    }
                    return ProcessOutput(exitCode: 0, stdout: Data(ios27TestsJSON.utf8), stderr: Data())
                }
                if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                    let is17 = (args.last ?? "").contains("17.0")
                    let key = is17 ? "17.0" : "27.3"
                    let path = genPaths.withLock { $0[key] ?? "" }
                    let l1 = is17 ? 1 : 0
                    let l2 = is17 ? 0 : 1
                    let payload = #"{"\#(path)":[{"line":1,"isExecutable":true,"executionCount":\#(l1)},{"line":2,"isExecutable":true,"executionCount":\#(l2)}]}"#
                    return ProcessOutput(exitCode: 0, stdout: Data(payload.utf8), stderr: Data())
                }
                if args.starts(with: ["xccov", "view", "--report", "--json"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(#"{"targets":[]}"#.utf8), stderr: Data())
                }
            }
            if args.contains("-enumerate-tests"),
               let idx = args.firstIndex(of: "-test-enumeration-output-path"), idx + 1 < args.count {
                try Data(enumJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            if args.contains("test-without-building"),
               let idx = args.firstIndex(of: "-resultBundlePath"), idx + 1 < args.count {
                try FileManager.default.createDirectory(atPath: args[idx + 1], withIntermediateDirectories: true)
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(eligibility: nil)
        )
        let config = SimphonyConfiguration(
            container: .project(Self.poc1ProjectPath),
            scheme: "PoC1FixtureTests",
            reuseBuild: false,
            coverage: CoverageConfiguration(enabled: true, formats: [.json]),
            outputDirectory: tempOut.path,
            onlyTesting: ["PoC1FixtureExtraTests"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .reportingFailure)
        let cov = try #require(outcome.report.coverage)
        #expect(cov.isPartial == true)
        // Identical generated file under primary and rebuilt DerivedData must merge into 1 file (2/2), NOT 2 files (2/4).
        #expect(cov.coveredLines == 2)
        #expect(cov.executableLines == 2)
    }

    @Test("Executes standalone Swift Package with -workspace packageDir, build reuse, parallel runs, merged xcresult, and combined coverage")
    func executesStandaloneSwiftPackageEndToEndMocked() async throws {
        let packageDir = Self.repoRoot.appendingPathComponent("Fixtures/SwiftPackage").standardizedFileURL.path
        let sourceFile = Self.repoRoot
            .appendingPathComponent("Fixtures/SwiftPackage/Sources/SwiftPackageFixture/RuntimeBadge.swift")
            .standardizedFileURL.path

        #expect(
            XcodebuildCommandBuilder.containerArguments(for: .package("\(packageDir)/Package.swift"))
                == ["-workspace", packageDir]
        )

        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-spm-exec-\(UUID().uuidString)", isDirectory: true)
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
              "testPlan": "SwiftPackageFixture",
              "enabledTests": [
                { "identifier": "SwiftPackageFixtureExtraTests/ExtraPackageTests/extraTargetIOS17()" },
                { "identifier": "SwiftPackageFixtureExtraTests/ExtraPackageTests/extraTargetIOS27()" }
              ],
              "disabledTests": []
            }
          ]
        }
        """

        let ios17ResultJSON = """
        {
          "testNodes": [
            {
              "name": "SwiftPackageFixtureExtraTests",
              "nodeType": "Unit test bundle",
              "children": [
                {
                  "name": "extraTargetIOS17",
                  "nodeIdentifier": "ExtraPackageTests/extraTargetIOS17()",
                  "nodeType": "Test Case",
                  "result": "Passed",
                  "durationInSeconds": 0.012
                }
              ]
            }
          ]
        }
        """

        let ios27ResultJSON = """
        {
          "testNodes": [
            {
              "name": "SwiftPackageFixtureExtraTests",
              "nodeType": "Unit test bundle",
              "children": [
                {
                  "name": "extraTargetIOS27",
                  "nodeIdentifier": "ExtraPackageTests/extraTargetIOS27()",
                  "nodeType": "Test Case",
                  "result": "Passed",
                  "durationInSeconds": 0.018
                }
              ]
            }
          ]
        }
        """

        let runner = RecordingMockProcessRunner { executable, args in
            if executable.hasSuffix("xcrun") {
                if args.starts(with: ["xcresulttool", "merge"]),
                   let outIdx = args.firstIndex(of: "--output-path"), outIdx + 1 < args.count {
                    try FileManager.default.createDirectory(atPath: args[outIdx + 1], withIntermediateDirectories: true)
                    return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
                }
                if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                    return ProcessOutput(exitCode: 0, stdout: Data(#"{"hasCoverage":true,"hasTestResults":true}"#.utf8), stderr: Data())
                }
                if args.starts(with: ["xcresulttool", "get", "test-results"]) {
                    let path = args.last ?? ""
                    let json = path.contains("ios-17.0") ? ios17ResultJSON : ios27ResultJSON
                    return ProcessOutput(exitCode: 0, stdout: Data(json.utf8), stderr: Data())
                }
                if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                    let is17 = (args.last ?? "").contains("ios-17.0")
                    let l1 = is17 ? 1 : 0
                    let l2 = is17 ? 0 : 1
                    let payload = #"{"\#(sourceFile)":[{"line":5,"isExecutable":true,"executionCount":\#(l1)},{"line":9,"isExecutable":true,"executionCount":\#(l2)}]}"#
                    return ProcessOutput(exitCode: 0, stdout: Data(payload.utf8), stderr: Data())
                }
                if args.starts(with: ["xccov", "view", "--report", "--json"]) {
                    let payload = #"{"targets":[{"name":"SwiftPackageFixture","files":[{"path":"\#(sourceFile)"}]}]}"#
                    return ProcessOutput(exitCode: 0, stdout: Data(payload.utf8), stderr: Data())
                }
            }
            if args.first == "build-for-testing",
               let ddIdx = args.firstIndex(of: "-derivedDataPath"), ddIdx + 1 < args.count {
                let productsDir = URL(fileURLWithPath: args[ddIdx + 1]).appendingPathComponent("Build/Products", isDirectory: true)
                try FileManager.default.createDirectory(at: productsDir, withIntermediateDirectories: true)
                return ProcessOutput(exitCode: 0, stdout: Data("BUILD SUCCEEDED\n".utf8), stderr: Data())
            }
            if args.contains("-enumerate-tests"),
               let idx = args.firstIndex(of: "-test-enumeration-output-path"), idx + 1 < args.count {
                try Data(enumJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
            if args.first == "test-without-building",
               let idx = args.firstIndex(of: "-resultBundlePath"), idx + 1 < args.count {
                try FileManager.default.createDirectory(atPath: args[idx + 1], withIntermediateDirectories: true)
                return ProcessOutput(exitCode: 0, stdout: Data("TEST SUCCEEDED\n".utf8), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }

        let executor = XcodebuildExecutor(
            processRunner: runner,
            catalogProvider: StaticCatalogProvider(catalog: catalog),
            destinationProvider: StaticDestinationProvider(
                eligibility: SchemeDestinationEligibility(compatibleSimulatorUDIDs: ["UDID-17-0", "UDID-27-3"])
            )
        )

        let config = SimphonyConfiguration(
            container: .package(packageDir),
            scheme: "SwiftPackageFixture",
            parallelism: 2,
            coverage: CoverageConfiguration(enabled: true, formats: [.json, .cobertura]),
            outputDirectory: tempOut.path,
            onlyTesting: ["SwiftPackageFixtureExtraTests"]
        )

        let outcome = try await executor.execute(configuration: config)
        #expect(outcome.exitCode == .success)
        #expect(outcome.report.totals.passed == 2)
        #expect(outcome.report.totals.failed == 0)
        #expect(outcome.report.combinedXCResultPath != nil)
        let coverage = try #require(outcome.report.coverage)
        #expect(coverage.coveredLines == 2)
        #expect(coverage.executableLines == 2)
        #expect(coverage.isPartial == false)
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("coverage/combined.json").path))
        #expect(FileManager.default.fileExists(atPath: tempOut.appendingPathComponent("coverage/cobertura.xml").path))

        let xcodebuildCommands = runner.commands.filter { $0.first?.hasSuffix("xcodebuild") == true }
        #expect(xcodebuildCommands.count == 4) // 1 build + 1 enumerate + 2 test-without-building
        for command in xcodebuildCommands {
            let wsIdx = try #require(command.firstIndex(of: "-workspace"))
            #expect(command[wsIdx + 1] == packageDir)
            let schemeIdx = try #require(command.firstIndex(of: "-scheme"))
            #expect(command[schemeIdx + 1] == "SwiftPackageFixture")
        }
    }
}
