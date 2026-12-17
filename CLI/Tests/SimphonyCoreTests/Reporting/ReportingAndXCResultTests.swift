import Foundation
import SimphonyCore
import SimphonyModel
import Testing

@Suite("XCResultParser & Report Formatters")
struct ReportingAndXCResultTests {
    @Test("Parses xcresulttool JSON using bundle name + nodeIdentifier (ignoring display name)")
    func parsesXCResultTestsJSON() throws {
        let json = """
        {
          "testNodes": [
            {
              "name": "AppTests",
              "nodeType": "Test Plan",
              "children": [
                {
                  "name": "AppTests",
                  "nodeType": "Unit test bundle",
                  "children": [
                    {
                      "name": "Free Test Display Name",
                      "nodeIdentifier": "freeFunc()",
                      "nodeType": "Test Case",
                      "result": "Passed",
                      "durationInSeconds": 0.012
                    },
                    {
                      "name": "Suite Display Name",
                      "nodeType": "Test Suite",
                      "children": [
                        {
                          "name": "Failing Test Display Name",
                          "nodeIdentifier": "NavigationSuite/testPush()",
                          "nodeType": "Test Case",
                          "result": "Failed",
                          "durationInSeconds": 0.045,
                          "children": [
                            {
                              "name": "Expectation failed: 1 == 2",
                              "nodeType": "Failure Message"
                            }
                          ]
                        },
                        {
                          "name": "Skipped Test",
                          "nodeIdentifier": "NavigationSuite/testLegacy()",
                          "nodeType": "Test Case",
                          "result": "Skipped",
                          "durationInSeconds": 0.0
                        }
                      ]
                    }
                  ]
                }
              ]
            }
          ]
        }
        """

        let cases = try XCResultParser().parse(jsonData: Data(json.utf8))
        #expect(cases.count == 3)

        let byID = Dictionary(uniqueKeysWithValues: cases.map { ($0.canonicalIdentifier, $0) })
        #expect(byID["AppTests/freeFunc()"]?.outcome == .passed)
        #expect(byID["AppTests/NavigationSuite/testPush()"]?.outcome == .failed)
        #expect(byID["AppTests/NavigationSuite/testPush()"]?.messages == ["Expectation failed: 1 == 2"])
        #expect(byID["AppTests/NavigationSuite/testLegacy()"]?.outcome == .skipped)
    }

    @Test("JUnit and Console formatters distinguish the same test across runtimes and escape XML")
    func junitAndConsoleFormattersDistinguishRuntimes() throws {
        let ios17Dest = ReportedDestination(deviceName: "iPhone 15", deviceUDID: "UDID-17")
        let ios27Dest = ReportedDestination(deviceName: "iPhone 17", deviceUDID: "UDID-27")

        let report = SimphonyReport(
            validationMode: .validated,
            scheme: "AppTests",
            buildConfiguration: "Debug",
            exitCode: .testFailure,
            totalDurationSeconds: 3.5,
            runtimes: [
                RuntimeSummary(
                    runtimeVersion: OSVersion(major: 17, minor: 0),
                    runtimeName: "iOS 17.0",
                    destination: ios17Dest,
                    passed: 1,
                    failed: 0,
                    skipped: 0,
                    durationSeconds: 1.5,
                    logPath: "/tmp/ios-17.0.log",
                    xcresultPath: "/tmp/ios-17.0.xcresult"
                ),
                RuntimeSummary(
                    runtimeVersion: OSVersion(major: 27, minor: 3),
                    runtimeName: "iOS 27.3",
                    destination: ios27Dest,
                    passed: 0,
                    failed: 1,
                    skipped: 0,
                    durationSeconds: 2.0,
                    logPath: "/tmp/ios-27.3.log",
                    xcresultPath: "/tmp/ios-27.3.xcresult"
                ),
            ],
            tests: [
                TestExecutionRecord(
                    identifier: "AppTests/NetworkSuite/testFetch()",
                    target: "AppTests",
                    suite: "NetworkSuite",
                    requestedConstraints: ["iOS 17", "iOS 27"],
                    effectiveRuntime: OSVersion(major: 17, minor: 0),
                    destination: ios17Dest,
                    status: .passed,
                    durationSeconds: 0.1
                ),
                TestExecutionRecord(
                    identifier: "AppTests/NetworkSuite/testFetch()",
                    target: "AppTests",
                    suite: "NetworkSuite",
                    requestedConstraints: ["iOS 17", "iOS 27"],
                    effectiveRuntime: OSVersion(major: 27, minor: 3),
                    destination: ios27Dest,
                    status: .failed,
                    durationSeconds: 0.2,
                    diagnostics: ["Expected <200> & \"OK\""]
                ),
            ],
            missingRequirements: [],
            warnings: ["[warning:uncorrelatedInventoryTest] Skipped XCTest entry 'AppTests/LegacySnapshotTestCase'."],
            errors: []
        )

        #expect(report.totals.passed == 1)
        #expect(report.totals.failed == 1)
        #expect(report.warnings.count == 1)

        let junit = JUnitReportFormatter().format(report)
        #expect(junit.contains(#"name="AppTests [iOS 17.0.0]""#))
        #expect(junit.contains(#"name="AppTests [iOS 27.3.0]""#))
        #expect(junit.contains(#"name="testFetch() [iOS 17.0.0]""#))
        #expect(junit.contains(#"name="testFetch() [iOS 27.3.0]""#))
        #expect(junit.contains("Expected &lt;200&gt; &amp; &quot;OK&quot;"))

        let console = ConsoleReportFormatter().format(report, outputDirectory: "/tmp/out")
        #expect(console.contains("iOS 17.0 (17.0.0)"))
        #expect(console.contains("iOS 27.3 (27.3.0)"))
        #expect(console.contains("Failed Tests (1):"))
        #expect(console.contains("Warnings (1):"))
        #expect(console.contains("LegacySnapshotTestCase"))
        #expect(console.contains("exit code 1"))

        let roundTripped = try JSONDecoder().decode(SimphonyReport.self, from: report.encodePrettyJSON())
        #expect(roundTripped == report)
    }

    @Test("JUnit distinguishes multiple missing runtime constraints and emits infrastructure error on global failure")
    func junitDistinguishesMissingRuntimesAndGlobalFailures() {
        let missingReport = SimphonyReport(
            validationMode: .validated,
            scheme: "AppTests",
            buildConfiguration: "Debug",
            exitCode: .incompleteCoverage,
            totalDurationSeconds: 0.5,
            runtimes: [],
            tests: [
                TestExecutionRecord(
                    identifier: "AppTests/Suite/dual()",
                    target: "AppTests",
                    suite: "Suite",
                    requestedConstraints: ["iOS 17", "iOS 18"],
                    effectiveRuntime: nil,
                    missingConstraint: "iOS 17",
                    destination: nil,
                    status: .missingRuntime,
                    durationSeconds: 0,
                    diagnostics: ["Runtime 'iOS 17' is not installed."]
                ),
                TestExecutionRecord(
                    identifier: "AppTests/Suite/dual()",
                    target: "AppTests",
                    suite: "Suite",
                    requestedConstraints: ["iOS 17", "iOS 18"],
                    effectiveRuntime: nil,
                    missingConstraint: "iOS 18",
                    destination: nil,
                    status: .missingRuntime,
                    durationSeconds: 0,
                    diagnostics: ["Runtime 'iOS 18' is not installed."]
                ),
            ],
            missingRequirements: [],
            errors: []
        )

        let missingXML = JUnitReportFormatter().format(missingReport)
        #expect(missingXML.contains(#"name="AppTests [missing-runtime: iOS 17]""#))
        #expect(missingXML.contains(#"name="AppTests [missing-runtime: iOS 18]""#))
        #expect(missingXML.contains(#"name="dual() [missing-runtime: iOS 17]""#))
        #expect(missingXML.contains(#"name="dual() [missing-runtime: iOS 18]""#))

        let globalFailureReport = SimphonyReport(
            validationMode: .provisional,
            scheme: "AppTests",
            buildConfiguration: "Debug",
            exitCode: .buildFailure,
            totalDurationSeconds: 1.2,
            runtimes: [],
            tests: [],
            missingRequirements: [],
            errors: ["xcodebuild build-for-testing failed with exit code 65."]
        )

        let globalXML = JUnitReportFormatter().format(globalFailureReport)
        #expect(globalXML.contains(#"tests="1" failures="0" errors="1""#))
        #expect(globalXML.contains(#"name="Simphony [infrastructure]""#))
        #expect(globalXML.contains(#"<error message="xcodebuild build-for-testing failed with exit code 65.">"#))
    }
}
