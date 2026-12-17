import Foundation
import os
import SimphonyCore
import SimphonyModel
import Testing

private final class StubProcessRunner: ProcessRunning {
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

@Suite("XCResultMerger, CoverageCollector & Cobertura Formatter")
struct CoverageAndMergerTests {
    @Test("CommandBuilder appends -enableCodeCoverage YES only when enabled and builds merge/xccov args")
    func commandBuilderCoverageArguments() {
        let buildNoCov = XcodebuildCommandBuilder.buildForTestingArguments(
            container: .project("App.xcodeproj"),
            scheme: "AppTests",
            configuration: "Debug",
            derivedDataPath: "/tmp/dd",
            destinationUDID: "UDID-1"
        )
        #expect(!buildNoCov.contains("-enableCodeCoverage"))

        let buildCov = XcodebuildCommandBuilder.buildForTestingArguments(
            container: .project("App.xcodeproj"),
            scheme: "AppTests",
            configuration: "Debug",
            derivedDataPath: "/tmp/dd",
            destinationUDID: "UDID-1",
            enableCodeCoverage: true
        )
        #expect(buildCov.suffix(2) == ["-enableCodeCoverage", "YES"])

        let testCov = XcodebuildCommandBuilder.testWithoutBuildingArguments(
            container: .project("App.xcodeproj"),
            scheme: "AppTests",
            configuration: "Debug",
            derivedDataPath: "/tmp/dd",
            destinationUDID: "UDID-1",
            onlyTestingResponseFile: "/tmp/only.txt",
            resultBundlePath: "/tmp/ios-17.0.xcresult",
            enableCodeCoverage: true
        )
        #expect(testCov.suffix(2) == ["-enableCodeCoverage", "YES"])

        let mergeArgs = XcodebuildCommandBuilder.xcresultMergeArguments(
            inputPaths: ["/tmp/a.xcresult", "/tmp/b.xcresult"],
            outputPath: "/tmp/combined.xcresult"
        )
        #expect(mergeArgs == ["xcresulttool", "merge", "/tmp/a.xcresult", "/tmp/b.xcresult", "--output-path", "/tmp/combined.xcresult"])
        #expect(XcodebuildCommandBuilder.xcresultContentAvailabilityArguments(xcresultPath: "/tmp/a.xcresult") == ["xcresulttool", "get", "content-availability", "--path", "/tmp/a.xcresult"])
        #expect(XcodebuildCommandBuilder.xccovArchiveJSONArguments(xcresultPath: "/tmp/a.xcresult") == ["xccov", "view", "--archive", "--json", "/tmp/a.xcresult"])
        #expect(XcodebuildCommandBuilder.xccovReportJSONArguments(xcresultPath: "/tmp/a.xcresult") == ["xccov", "view", "--report", "--json", "/tmp/a.xcresult"])
    }

    @Test("XCResultMerger handles 0, 1 (copy), and 2+ (xcresulttool merge) bundles and cleans stale output")
    func xcresultMergerModes() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-merger-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let runner = StubProcessRunner { _, args in
            if args.first == "xcresulttool", args.dropFirst().first == "merge",
               let outIdx = args.firstIndex(of: "--output-path"), outIdx + 1 < args.count {
                try FileManager.default.createDirectory(
                    atPath: args[outIdx + 1],
                    withIntermediateDirectories: true
                )
            }
            return ProcessOutput(exitCode: 0, stdout: Data(), stderr: Data())
        }
        let merger = XCResultMerger(processRunner: runner)
        let combinedPath = tempDir.appendingPathComponent("combined.xcresult").path

        // 0 inputs -> nil, no process invoked
        let emptyResult = try await merger.merge(xcresultPaths: [], outputPath: combinedPath)
        #expect(emptyResult == nil)
        #expect(runner.commands.isEmpty)

        // 1 input -> copied directly without calling xcresulttool merge
        let firstBundle = tempDir.appendingPathComponent("ios-17.0.xcresult", isDirectory: true)
        try FileManager.default.createDirectory(at: firstBundle, withIntermediateDirectories: true)
        try Data("marker-17".utf8).write(to: firstBundle.appendingPathComponent("Info.plist"))

        let singleResult = try await merger.merge(xcresultPaths: [firstBundle.path], outputPath: combinedPath)
        #expect(singleResult == combinedPath)
        #expect(runner.commands.isEmpty)
        let copiedMarker = try String(contentsOf: URL(fileURLWithPath: combinedPath).appendingPathComponent("Info.plist"), encoding: .utf8)
        #expect(copiedMarker == "marker-17")

        // 2 inputs -> removes stale combined.xcresult and calls xcresulttool merge
        let secondBundle = tempDir.appendingPathComponent("ios-27.3.xcresult", isDirectory: true)
        try FileManager.default.createDirectory(at: secondBundle, withIntermediateDirectories: true)

        let multiResult = try await merger.merge(
            xcresultPaths: [firstBundle.path, secondBundle.path],
            outputPath: combinedPath
        )
        #expect(multiResult == combinedPath)
        #expect(runner.commands.count == 1)
        #expect(runner.commands[0].contains("merge"))
        #expect(FileManager.default.fileExists(atPath: combinedPath))
    }

    @Test("CoverageCollector unions exclusive lines, sums shared counts, ignores stderr noise, and deduplicates SPM targets")
    func coverageUnionAndDeduplication() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-cov-union-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // File has 5 executable lines:
        // L4 (shared: 3 + 4 = 7), L15 (iOS 27 only: 0 + 1 = 1), L17 (iOS 17 only: 1 + 0 = 1),
        // L22 (iOS 27 only: 0 + 1 = 1), L36 (never covered: 0 + 0 = 0).
        // iOS 17 covers 2/5 (40%), iOS 27 covers 3/5 (60%).
        // Union MUST be 4/5 (80%), NOT average (50%)!
        let ios17Archive = """
        {
          "/repo/Sources/Feature/Switch.swift": [
            {"line": 1, "isExecutable": false},
            {"line": 4, "isExecutable": true, "executionCount": 3},
            {"line": 15, "isExecutable": true, "executionCount": 0},
            {"line": 17, "isExecutable": true, "executionCount": 1},
            {"line": 22, "isExecutable": true, "executionCount": 0},
            {"line": 36, "isExecutable": true, "executionCount": 0}
          ]
        }
        """

        let ios27Archive = """
        {
          "/repo/Sources/Feature/Switch.swift": [
            {"line": 1, "isExecutable": false},
            {"line": 4, "isExecutable": true, "executionCount": 4},
            {"line": 15, "isExecutable": true, "executionCount": 1},
            {"line": 17, "isExecutable": true, "executionCount": 0},
            {"line": 22, "isExecutable": true, "executionCount": 1},
            {"line": 36, "isExecutable": true, "executionCount": 0}
          ]
        }
        """

        // Simulate SPM --report where the same source file appears in BOTH library target and test target.
        let reportJSON = """
        {
          "targets": [
            {"name": "FeatureKit", "files": [{"path": "/repo/Sources/Feature/Switch.swift"}]},
            {"name": "FeatureKitTests", "files": [{"path": "/repo/Sources/Feature/Switch.swift"}]}
          ]
        }
        """

        let runner = StubProcessRunner { _, args in
            if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                return ProcessOutput(
                    exitCode: 0,
                    stdout: Data(#"{"hasCoverage": true, "hasTestResults": true, "hasDiagnostics": true}"#.utf8),
                    stderr: Data()
                )
            }
            if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                let path = args.last ?? ""
                let payload = path.contains("17.0") ? ios17Archive : ios27Archive
                return ProcessOutput(
                    exitCode: 0,
                    stdout: Data(payload.utf8),
                    stderr: Data("CoreSimulatorService connection became invalid.\n".utf8)
                )
            }
            if args.starts(with: ["xccov", "view", "--report", "--json"]) {
                return ProcessOutput(exitCode: 0, stdout: Data(reportJSON.utf8), stderr: Data())
            }
            return ProcessOutput(exitCode: 1, stdout: Data(), stderr: Data("Unexpected".utf8))
        }

        let collector = CoverageCollector(processRunner: runner)
        let result = try await collector.collect(
            inputs: [
                RuntimeCoverageInput(
                    runtimeVersion: OSVersion(major: 17, minor: 0),
                    runtimeName: "iOS 17.0",
                    slug: "ios-17.0",
                    xcresultPath: "/tmp/ios-17.0.xcresult"
                ),
                RuntimeCoverageInput(
                    runtimeVersion: OSVersion(major: 27, minor: 3),
                    runtimeName: "iOS 27.3",
                    slug: "ios-27.3",
                    xcresultPath: "/tmp/ios-27.3.xcresult"
                ),
            ],
            coverageRuntimesDirectory: tempDir
        )

        #expect(result.combined.isPartial == false)
        #expect(result.combined.missingRuntimes.isEmpty)
        #expect(result.combined.executableLines == 5)
        #expect(result.combined.coveredLines == 4)
        #expect(abs(result.combined.lineCoverage - 0.8) < 0.0001)
        #expect(result.combined.files.count == 1)

        let file = try #require(result.combined.files.first)
        let countsByLine = Dictionary(uniqueKeysWithValues: file.lines.map { ($0.line, $0.executionCount) })
        #expect(countsByLine[4] == 7)
        #expect(countsByLine[15] == 1)
        #expect(countsByLine[17] == 1)
        #expect(countsByLine[22] == 1)
        #expect(countsByLine[36] == 0)

        // Cobertura XML should assign the file once under non-test primary package FeatureKit (not duplicated).
        let xml = CoberturaReportFormatter().format(result.combined, timestamp: 1_700_000_000)
        #expect(xml.contains(#"lines-covered="4" lines-valid="5""#))
        #expect(xml.contains(#"line-rate="0.8000""#))
        #expect(xml.contains(#"<package name="FeatureKit""#))
        #expect(!xml.contains(#"<package name="FeatureKitTests""#))
        #expect(xml.contains(#"<line number="4" hits="7" branch="false"/>"#))
        #expect(xml.contains(#"<line number="36" hits="0" branch="false"/>"#))
    }

    @Test("CoverageCollector flags partial coverage when a runtime has hasCoverage=false or is missing")
    func partialCoverageDetection() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-cov-partial-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ios17Archive = """
        {
          "/repo/Sources/App.swift": [
            {"line": 10, "isExecutable": true, "executionCount": 1},
            {"line": 11, "isExecutable": true, "executionCount": 0}
          ]
        }
        """

        let runner = StubProcessRunner { _, args in
            if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                let path = args.last ?? ""
                let hasCov = path.contains("17.0")
                return ProcessOutput(
                    exitCode: 0,
                    stdout: Data(#"{"hasCoverage": \#(hasCov), "hasTestResults": true}"#.utf8),
                    stderr: Data()
                )
            }
            if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                return ProcessOutput(exitCode: 0, stdout: Data(ios17Archive.utf8), stderr: Data())
            }
            return ProcessOutput(exitCode: 0, stdout: Data(#"{"targets":[]}"#.utf8), stderr: Data())
        }

        let collector = CoverageCollector(processRunner: runner)
        let result = try await collector.collect(
            inputs: [
                RuntimeCoverageInput(
                    runtimeVersion: OSVersion(major: 17, minor: 0),
                    runtimeName: "iOS 17.0",
                    slug: "ios-17.0",
                    xcresultPath: "/tmp/ios-17.0.xcresult"
                ),
                RuntimeCoverageInput(
                    runtimeVersion: OSVersion(major: 27, minor: 3),
                    runtimeName: "iOS 27.3",
                    slug: "ios-27.3",
                    xcresultPath: "/tmp/ios-27.3.xcresult"
                ),
            ],
            missingRuntimeLabels: ["iOS 18"],
            coverageRuntimesDirectory: tempDir
        )

        #expect(result.combined.isPartial == true)
        #expect(result.combined.missingRuntimes == ["iOS 18", "iOS 27.3"])
        #expect(result.combined.coveredLines == 1)
        #expect(result.combined.executableLines == 2)
        #expect(result.perRuntimeReports.count == 1)
        #expect(result.warnings.contains { $0.contains("partial") })
    }

    @Test("ConsoleReportFormatter renders combined coverage summary, partial banner, and artifact paths")
    func consoleFormatsCoverageAndCombinedXCResult() {
        let coverage = CoverageSummary(
            isPartial: true,
            missingRuntimes: ["iOS 27.3"],
            coveredLines: 16,
            executableLines: 27,
            combinedJSONPath: "/tmp/out/coverage/combined.json",
            coberturaXMLPath: "/tmp/out/coverage/cobertura.xml",
            runtimes: [
                RuntimeCoverageSummary(
                    runtimeVersion: OSVersion(major: 17, minor: 0),
                    runtimeName: "iOS 17.0",
                    hasCoverage: true,
                    coveredLines: 16,
                    executableLines: 27,
                    reportPath: "/tmp/out/coverage/runtimes/ios-17.0.json"
                ),
                RuntimeCoverageSummary(
                    runtimeVersion: OSVersion(major: 27, minor: 3),
                    runtimeName: "iOS 27.3",
                    hasCoverage: false,
                    coveredLines: 0,
                    executableLines: 0,
                    reportPath: nil
                ),
            ]
        )

        let report = SimphonyReport(
            validationMode: .validated,
            scheme: "AppTests",
            buildConfiguration: "Debug",
            exitCode: .success,
            totalDurationSeconds: 2.0,
            runtimes: [],
            tests: [],
            missingRequirements: [],
            combinedXCResultPath: "/tmp/out/xcresults/combined.xcresult",
            coverage: coverage,
            errors: []
        )

        let console = ConsoleReportFormatter().format(report, outputDirectory: "/tmp/out")
        #expect(console.contains("Code Coverage (Partial):"))
        #expect(console.contains("iOS 17.0 (17.0.0): 59.26% (16/27 lines)"))
        #expect(console.contains("iOS 27.3 (27.3.0): unavailable"))
        #expect(console.contains("Combined: 59.26% (16/27 lines)"))
        #expect(console.contains("Partial coverage — missing: iOS 27.3"))
        #expect(console.contains("Combined XCResult: /tmp/out/xcresults/combined.xcresult"))
        #expect(console.contains("Coverage JSON: /tmp/out/coverage/combined.json"))
        #expect(console.contains("Coverage Cobertura: /tmp/out/coverage/cobertura.xml"))
    }
}
