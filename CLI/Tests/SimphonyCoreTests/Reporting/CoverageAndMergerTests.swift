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

    @Test("XCResultMerger stages merge atomically and leaves no partial combined.xcresult on failure")
    func xcresultMergerDoesNotLeavePartialBundleOnFailure() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-merger-fail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let first = tempDir.appendingPathComponent("ios-17.0.xcresult", isDirectory: true)
        let second = tempDir.appendingPathComponent("ios-27.3.xcresult", isDirectory: true)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)

        let combinedPath = tempDir.appendingPathComponent("combined.xcresult").path

        let runner = StubProcessRunner { _, args in
            if args.starts(with: ["xcresulttool", "merge"]),
               let outIdx = args.firstIndex(of: "--output-path"), outIdx + 1 < args.count {
                // Simulate xcresulttool writing partial output before failing.
                try FileManager.default.createDirectory(atPath: args[outIdx + 1], withIntermediateDirectories: true)
                try Data("partial".utf8).write(
                    to: URL(fileURLWithPath: args[outIdx + 1]).appendingPathComponent("partial.tmp")
                )
            }
            return ProcessOutput(exitCode: 1, stdout: Data(), stderr: Data("corrupt bundle".utf8))
        }

        let merger = XCResultMerger(processRunner: runner)
        await #expect(throws: XCResultMergeError.self) {
            _ = try await merger.merge(xcresultPaths: [first.path, second.path], outputPath: combinedPath)
        }
        #expect(!FileManager.default.fileExists(atPath: combinedPath))
    }

    @Test("CoverageCollector warns when xccov --report target membership lookup fails")
    func coverageCollectorWarnsOnTargetMembershipFailure() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-cov-membership-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let archive = """
        {
          "/repo/Sources/App.swift": [
            {"line": 1, "isExecutable": true, "executionCount": 1}
          ]
        }
        """

        let runner = StubProcessRunner { _, args in
            if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                return ProcessOutput(exitCode: 0, stdout: Data(#"{"hasCoverage":true}"#.utf8), stderr: Data())
            }
            if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                return ProcessOutput(exitCode: 0, stdout: Data(archive.utf8), stderr: Data())
            }
            if args.starts(with: ["xccov", "view", "--report", "--json"]) {
                return ProcessOutput(exitCode: 1, stdout: Data(), stderr: Data("report unavailable".utf8))
            }
            return ProcessOutput(exitCode: 1, stdout: Data(), stderr: Data())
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
            ],
            coverageRuntimesDirectory: tempDir
        )

        #expect(result.combined.coveredLines == 1)
        #expect(result.warnings.contains { $0.localizedCaseInsensitiveContains("target membership") })
    }

    @Test("Normalizes rebuild DerivedData source paths only when SHA-256 matches and flags unverified paths as partial")
    func rebuildDerivedDataPathNormalization() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-rebuild-norm-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primaryDD = tempDir.appendingPathComponent("DerivedData", isDirectory: true)
        let rebuildDD = tempDir.appendingPathComponent("DerivedData-fallback-ios-27.3", isDirectory: true)

        let sameRelPath = "SourcePackages/checkouts/Foo/Sources/Logic.swift"
        let diffRelPath = "Build/Intermediates.noindex/Generated/Config.swift"

        let primarySame = primaryDD.appendingPathComponent(sameRelPath)
        let rebuildSame = rebuildDD.appendingPathComponent(sameRelPath)
        let primaryDiff = primaryDD.appendingPathComponent(diffRelPath)
        let rebuildDiff = rebuildDD.appendingPathComponent(diffRelPath)

        for url in [primarySame, rebuildSame, primaryDiff, rebuildDiff] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try Data("func logic() { return 1 }\n".utf8).write(to: primarySame)
        try Data("func logic() { return 1 }\n".utf8).write(to: rebuildSame)
        try Data("let buildID = 1\n".utf8).write(to: primaryDiff)
        try Data("let buildID = 2\n".utf8).write(to: rebuildDiff)

        let primaryArchive: [String: [LineCoverage]] = [
            primarySame.standardizedFileURL.path: [
                LineCoverage(line: 10, isExecutable: true, executionCount: 1),
                LineCoverage(line: 11, isExecutable: true, executionCount: 0),
            ],
        ]
        let rebuildArchive: [String: [LineCoverage]] = [
            rebuildSame.standardizedFileURL.path: [
                LineCoverage(line: 10, isExecutable: true, executionCount: 0),
                LineCoverage(line: 11, isExecutable: true, executionCount: 1),
            ],
            rebuildDiff.standardizedFileURL.path: [
                LineCoverage(line: 1, isExecutable: true, executionCount: 1),
            ],
        ]

        let normalized = CoverageCollector.normalizeRebuildDerivedDataPaths(
            archive: rebuildArchive,
            targetMembership: [:],
            runtimeDerivedDataPath: rebuildDD.path,
            primaryDerivedDataPath: primaryDD.path
        )

        // Identical SHA-256 file is remapped to primary path and merges cleanly to 2/2 (100%).
        #expect(normalized.archive[primarySame.standardizedFileURL.path] != nil)
        #expect(normalized.archive[rebuildSame.standardizedFileURL.path] == nil)

        // Divergent file is NOT blindly merged and is reported in unverifiedPaths.
        #expect(normalized.unverifiedPaths == [rebuildDiff.standardizedFileURL.path])

        let merged = CoverageCollector.mergeArchives([primaryArchive, normalized.archive])
        let logicLines = try #require(merged[primarySame.standardizedFileURL.path])
        let covered = logicLines.filter { $0.isExecutable && $0.executionCount > 0 }.count
        #expect(covered == 2)
        #expect(logicLines.count == 2)
    }

    @Test("Accumulates hits and target membership without overwriting when archive paths converge on the same canonical path")
    func convergingArchivePathsAccumulateHitsAndMembership() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-converge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primaryDD = tempDir.appendingPathComponent("DerivedData", isDirectory: true)
        let rebuildDD = tempDir.appendingPathComponent("DerivedData-fallback-ios-27.3", isDirectory: true)
        let primaryFile = primaryDD.appendingPathComponent("Sources/Foo.swift")
        let rebuildFile = rebuildDD.appendingPathComponent("Sources/Foo.swift")

        try FileManager.default.createDirectory(at: primaryFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rebuildFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("func foo() {}\n".utf8).write(to: primaryFile)
        try Data("func foo() {}\n".utf8).write(to: rebuildFile)

        let primaryPath = primaryFile.standardizedFileURL.path
        let rebuildPath = rebuildFile.standardizedFileURL.path

        // Single archive containing BOTH canonical primary path and remappable rebuild path (with shared + exclusive hits).
        let archive: [String: [LineCoverage]] = [
            primaryPath: [
                LineCoverage(line: 10, isExecutable: true, executionCount: 2),
                LineCoverage(line: 11, isExecutable: true, executionCount: 0),
                LineCoverage(line: 12, isExecutable: true, executionCount: 3),
            ],
            rebuildPath: [
                LineCoverage(line: 10, isExecutable: true, executionCount: 0),
                LineCoverage(line: 11, isExecutable: true, executionCount: 1),
                LineCoverage(line: 12, isExecutable: true, executionCount: 4),
            ],
        ]
        let membership: [String: Set<String>] = [
            primaryPath: ["TargetA"],
            rebuildPath: ["TargetB"],
        ]

        let normalized = CoverageCollector.normalizeRebuildDerivedDataPaths(
            archive: archive,
            targetMembership: membership,
            runtimeDerivedDataPath: rebuildDD.path,
            primaryDerivedDataPath: primaryDD.path
        )

        #expect(normalized.unverifiedPaths.isEmpty)
        #expect(normalized.archive.count == 1)
        let mergedLines = try #require(normalized.archive[primaryPath])
        let countsByLine = Dictionary(uniqueKeysWithValues: mergedLines.map { ($0.line, $0.executionCount) })
        #expect(countsByLine[10] == 2)
        #expect(countsByLine[11] == 1)
        #expect(countsByLine[12] == 7)
        #expect(normalized.targetMembership[primaryPath] == ["TargetA", "TargetB"])

        // Also verify parseArchiveJSON merges raw paths that standardize to the same canonical path.
        let duplicateRawJSON = """
        {
          "/repo/Sources/Foo.swift": [
            {"line": 10, "isExecutable": true, "executionCount": 1},
            {"line": 11, "isExecutable": true, "executionCount": 0}
          ],
          "/repo/Sources/./Foo.swift": [
            {"line": 10, "isExecutable": true, "executionCount": 2},
            {"line": 11, "isExecutable": true, "executionCount": 1}
          ]
        }
        """
        let parsed = try CoverageCollector.parseArchiveJSON(Data(duplicateRawJSON.utf8))
        #expect(parsed.count == 1)
        let parsedLines = try #require(parsed["/repo/Sources/Foo.swift"])
        let parsedCounts = Dictionary(uniqueKeysWithValues: parsedLines.map { ($0.line, $0.executionCount) })
        #expect(parsedCounts[10] == 3)
        #expect(parsedCounts[11] == 1)
    }

    @Test("Records collection error (exit 7 policy) and preserves diagnostic artifacts when rebuild source identity is unverified")
    func unverifiedRebuildPathsTriggerCollectionError() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-unverified-rebuild-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primaryDD = tempDir.appendingPathComponent("DerivedData", isDirectory: true)
        let rebuildDD = tempDir.appendingPathComponent("DerivedData-ios-17.0", isDirectory: true)
        let unverifiedSource = rebuildDD.appendingPathComponent("Build/Intermediates.noindex/Generated.swift")
        try FileManager.default.createDirectory(at: unverifiedSource.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("let generated = 1\n".utf8).write(to: unverifiedSource)

        let archiveJSON = """
        {
          "\(unverifiedSource.standardizedFileURL.path)": [
            {"line": 1, "isExecutable": true, "executionCount": 1}
          ]
        }
        """

        let runner = StubProcessRunner { _, args in
            if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                return ProcessOutput(exitCode: 0, stdout: Data(#"{"hasCoverage":true,"hasTestResults":true}"#.utf8), stderr: Data())
            }
            if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                return ProcessOutput(exitCode: 0, stdout: Data(archiveJSON.utf8), stderr: Data())
            }
            if args.starts(with: ["xccov", "view", "--report", "--json"]) {
                return ProcessOutput(exitCode: 0, stdout: Data(#"{"targets":[]}"#.utf8), stderr: Data())
            }
            return ProcessOutput(exitCode: 1, stdout: Data(), stderr: Data())
        }

        let collector = CoverageCollector(processRunner: runner)
        let result = try await collector.collect(
            inputs: [
                RuntimeCoverageInput(
                    runtimeVersion: OSVersion(major: 17, minor: 0),
                    runtimeName: "iOS 17.0",
                    slug: "ios-17.0",
                    xcresultPath: "/tmp/ios-17.0.xcresult",
                    derivedDataPath: rebuildDD.path,
                    usedIndependentRebuild: true
                ),
            ],
            primaryDerivedDataPath: primaryDD.path,
            coverageRuntimesDirectory: tempDir.appendingPathComponent("runtimes", isDirectory: true)
        )

        #expect(result.hasValidCoverage == true)
        #expect(result.combined.isPartial == true)
        #expect(result.combined.partialReasons.contains("unverified-rebuild-paths: iOS 17.0"))
        #expect(result.hasCollectionErrors == true)
        #expect(result.errors.contains { $0.contains("unverified") || $0.contains("DerivedData-scoped") })
    }

    @Test("Falls back to direct xccov extraction when xcresulttool get content-availability is unsupported (Xcode 16.0-16.2)")
    func fallsBackWhenContentAvailabilityIsUnsupported() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-pre163-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let archiveJSON = """
        {
          "/repo/Sources/App.swift": [
            {"line": 1, "isExecutable": true, "executionCount": 2},
            {"line": 2, "isExecutable": true, "executionCount": 1}
          ]
        }
        """

        let pre163Error = "Error: Unexpected argument 'content-availability'\nUsage: xcresulttool get <subcommand>\n"

        // Case 1: content-availability unsupported, xccov succeeds -> valid coverage collected with zero errors.
        let validRunner = StubProcessRunner { _, args in
            if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                return ProcessOutput(exitCode: 64, stdout: Data(), stderr: Data(pre163Error.utf8))
            }
            if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                return ProcessOutput(exitCode: 0, stdout: Data(archiveJSON.utf8), stderr: Data())
            }
            if args.starts(with: ["xccov", "view", "--report", "--json"]) {
                return ProcessOutput(exitCode: 0, stdout: Data(#"{"targets":[]}"#.utf8), stderr: Data())
            }
            return ProcessOutput(exitCode: 1, stdout: Data(), stderr: Data())
        }

        let validResult = try await CoverageCollector(processRunner: validRunner).collect(
            inputs: [
                RuntimeCoverageInput(
                    runtimeVersion: OSVersion(major: 17, minor: 0),
                    runtimeName: "iOS 17.0",
                    slug: "ios-17.0",
                    xcresultPath: "/tmp/ios-17.0.xcresult"
                ),
            ],
            coverageRuntimesDirectory: tempDir
        )
        #expect(validResult.hasCollectionErrors == false)
        #expect(validResult.combined.isPartial == false)
        #expect(validResult.combined.coveredLines == 2)
        #expect(validResult.combined.executableLines == 2)

        // Case 2: content-availability unsupported AND bundle actually lacks coverage -> still fails closed.
        let missingCovRunner = StubProcessRunner { _, args in
            if args.starts(with: ["xcresulttool", "get", "content-availability"]) {
                return ProcessOutput(exitCode: 64, stdout: Data(), stderr: Data(pre163Error.utf8))
            }
            if args.starts(with: ["xccov", "view", "--archive", "--json"]) {
                return ProcessOutput(exitCode: 1, stdout: Data(), stderr: Data("Error: No coverage data in bundle".utf8))
            }
            return ProcessOutput(exitCode: 1, stdout: Data(), stderr: Data())
        }

        let missingResult = try await CoverageCollector(processRunner: missingCovRunner).collect(
            inputs: [
                RuntimeCoverageInput(
                    runtimeVersion: OSVersion(major: 17, minor: 0),
                    runtimeName: "iOS 17.0",
                    slug: "ios-17.0",
                    xcresultPath: "/tmp/ios-17.0.xcresult"
                ),
            ],
            coverageRuntimesDirectory: tempDir
        )
        #expect(missingResult.hasCollectionErrors == true)
        #expect(missingResult.hasValidCoverage == false)
        #expect(missingResult.combined.isPartial == true)
    }
}
