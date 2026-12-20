import Foundation
import SimphonyCore
import Testing

@Suite("SimphonyCLI Integration")
struct SimphonyCLITests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // SimphonyCLITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // CLI
            .deletingLastPathComponent() // repo root
    }

    private static func findSimphonyBinary() throws -> URL {
        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            let candidate = bundle.bundleURL
                .deletingLastPathComponent()
                .appendingPathComponent("simphony")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }

        let fallback = repoRoot.appendingPathComponent("CLI/.build/debug/simphony")
        if FileManager.default.isExecutableFile(atPath: fallback.path) {
            return fallback
        }

        throw SimphonyCLITestError.binaryNotFound
    }

    private enum SimphonyCLITestError: Error {
        case binaryNotFound
    }

    @Test("Prints version 0.2.2 and exits 0")
    func printsVersion() async throws {
        let binary = try Self.findSimphonyBinary()
        let output = try await SystemProcessRunner().run(
            executable: binary.path,
            arguments: ["--version"]
        )
        #expect(output.exitCode == 0)
        #expect(output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "0.2.2")
    }

    @Test("Prints top-level help listing test, plan, and doctor subcommands")
    func printsHelp() async throws {
        let binary = try Self.findSimphonyBinary()
        let output = try await SystemProcessRunner().run(
            executable: binary.path,
            arguments: ["--help"]
        )
        #expect(output.exitCode == 0)
        #expect(output.stdoutString.contains("test"))
        #expect(output.stdoutString.contains("plan"))
        #expect(output.stdoutString.contains("doctor"))
    }

    @Test("Exits with code 2 when --project and --workspace are both passed")
    func mutuallyExclusiveProjectAndWorkspaceExits2() async throws {
        let binary = try Self.findSimphonyBinary()
        let output = try await SystemProcessRunner().run(
            executable: binary.path,
            arguments: [
                "plan",
                "--project", "A.xcodeproj",
                "--workspace", "B.xcworkspace",
                "--scheme", "AppTests",
            ]
        )
        #expect(output.exitCode == SimphonyExitCode.invalidConfiguration.rawValue)
        #expect(output.stderrString.contains("mutually exclusive"))
    }

    @Test("Exits with code 6 when project container does not exist")
    func missingProjectExits6() async throws {
        let binary = try Self.findSimphonyBinary()
        let output = try await SystemProcessRunner().run(
            executable: binary.path,
            arguments: [
                "plan",
                "--project", "/nonexistent/Missing.xcodeproj",
                "--scheme", "AppTests",
            ]
        )
        #expect(output.exitCode == SimphonyExitCode.discoveryFailure.rawValue)
        #expect(output.stderrString.contains("Discovery error"))
    }

    @Test("Exits with code 2 when --scheme is missing")
    func missingSchemeExits2() async throws {
        let binary = try Self.findSimphonyBinary()
        let output = try await SystemProcessRunner().run(
            executable: binary.path,
            arguments: [
                "plan",
                "--project", "App.xcodeproj",
            ]
        )
        #expect(output.exitCode == SimphonyExitCode.invalidConfiguration.rawValue)
        #expect(output.stderrString.contains("scheme"))
    }

    @Test("Doctor exits with code 2 when --config points to malformed YAML")
    func doctorMalformedConfigExits2() async throws {
        let binary = try Self.findSimphonyBinary()
        let badConfig = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-bad-\(UUID().uuidString).yml")
        try Data("version: 99\nproject:\n  scheme: AppTests\n".utf8).write(to: badConfig)
        defer { try? FileManager.default.removeItem(at: badConfig) }

        let output = try await SystemProcessRunner().run(
            executable: binary.path,
            arguments: ["doctor", "--config", badConfig.path]
        )
        #expect(output.exitCode == SimphonyExitCode.invalidConfiguration.rawValue)
        #expect(output.stdoutString.contains("[FAIL] Configuration"))
    }

    @Test("Dry-run shell-quotes paths with spaces and displays showdestinations, build, enumerate, and test commands")
    func dryRunShellEscapesAndShowsAllSteps() async throws {
        let binary = try Self.findSimphonyBinary()
        let projectPath = Self.repoRoot
            .appendingPathComponent("Fixtures/XcodeProject/PoC1Fixture.xcodeproj")
            .path

        // Select the unconstrained fixture test so this CLI integration test works on any installed iOS runtime (local or CI).
        let output = try await SystemProcessRunner().run(
            executable: binary.path,
            arguments: [
                "test",
                "--project", projectPath,
                "--scheme", "PoC1FixtureTests",
                "--only-testing", "PoC1FixtureTests/TopLevelRuntimeTests/unconstrainedRunsEverywhere()",
                "--output", "/tmp/simphony path with spaces",
                "--no-reuse-build",
                "--dry-run",
            ]
        )

        #expect(output.exitCode == 0)
        let stdout = output.stdoutString
        #expect(stdout.contains("-showdestinations"))
        #expect(stdout.contains("build-for-testing"))
        #expect(stdout.contains("-enumerate-tests"))
        #expect(stdout.contains("test-without-building"))
        #expect(stdout.contains("'/tmp/simphony path with spaces/tmp/DerivedData'"))
        // Dry-run must show the shared package directory the real run passes to every xcodebuild step.
        let xcodebuildLines = stdout.split(separator: "\n").filter { $0.contains("build-for-testing") || $0.contains("test-without-building") }
        #expect(xcodebuildLines.count == 3)
        for line in xcodebuildLines {
            #expect(line.contains("-clonedSourcePackagesDirPath '/tmp/simphony path with spaces/tmp/SourcePackages'"))
            #expect(line.contains("-skipPackageUpdates") == !line.contains("build-for-testing"))
        }
    }

    @Test("Dry-run uses --source-packages-path as the package directory for every xcodebuild step")
    func dryRunUsesSourcePackagesPath() async throws {
        let binary = try Self.findSimphonyBinary()
        let projectPath = Self.repoRoot
            .appendingPathComponent("Fixtures/XcodeProject/PoC1Fixture.xcodeproj")
            .path

        let output = try await SystemProcessRunner().run(
            executable: binary.path,
            arguments: [
                "test",
                "--project", projectPath,
                "--scheme", "PoC1FixtureTests",
                "--only-testing", "PoC1FixtureTests/TopLevelRuntimeTests/unconstrainedRunsEverywhere()",
                "--source-packages-path", "/tmp/spm-cache",
                "--dry-run",
            ]
        )

        #expect(output.exitCode == 0)
        let xcodebuildLines = output.stdoutString.split(separator: "\n").filter { $0.contains("build-for-testing") || $0.contains("test-without-building") }
        #expect(xcodebuildLines.count == 3)
        for line in xcodebuildLines {
            #expect(line.contains("-clonedSourcePackagesDirPath /tmp/spm-cache"))
        }
    }

    @Test("Plan refuses to overwrite plan.json when output directory is locked by an active run")
    func planRespectsOutputDirectoryLock() async throws {
        let binary = try Self.findSimphonyBinary()
        let projectPath = Self.repoRoot
            .appendingPathComponent("Fixtures/XcodeProject/PoC1Fixture.xcodeproj")
            .path

        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-plan-lock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempOut, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let sentinelPlan = tempOut.appendingPathComponent("plan.json")
        try Data("{\"sentinel\":true}\n".utf8).write(to: sentinelPlan)

        let heldLock = try OutputDirectoryLock.acquire(in: tempOut)
        defer { heldLock.release() }

        let output = try await SystemProcessRunner().run(
            executable: binary.path,
            arguments: [
                "plan",
                "--project", projectPath,
                "--scheme", "PoC1FixtureTests",
                "--only-testing", "PoC1FixtureTests/TopLevelRuntimeTests/unconstrainedRunsEverywhere()",
                "--output", tempOut.path,
            ]
        )

        #expect(output.exitCode == SimphonyExitCode.executionFailure.rawValue)
        #expect(output.stderrString.contains("Lock error"))
        let contentAfter = try String(contentsOf: sentinelPlan, encoding: .utf8)
        #expect(contentAfter == "{\"sentinel\":true}\n")
    }

    @Test("Dry-run with --coverage displays -enableCodeCoverage YES on build and test commands")
    func dryRunWithCoverageDisplaysFlag() async throws {
        let binary = try Self.findSimphonyBinary()
        let projectPath = Self.repoRoot
            .appendingPathComponent("Fixtures/XcodeProject/PoC1Fixture.xcodeproj")
            .path

        let output = try await SystemProcessRunner().run(
            executable: binary.path,
            arguments: [
                "test",
                "--project", projectPath,
                "--scheme", "PoC1FixtureTests",
                "--only-testing", "PoC1FixtureTests/TopLevelRuntimeTests/unconstrainedRunsEverywhere()",
                "--coverage",
                "--dry-run",
            ]
        )

        #expect(output.exitCode == 0)
        let stdout = output.stdoutString
        #expect(stdout.contains("-enableCodeCoverage YES"))
    }

    @Test("Exits with code 2 when --coverage-format is invalid")
    func invalidCoverageFormatExits2() async throws {
        let binary = try Self.findSimphonyBinary()
        let output = try await SystemProcessRunner().run(
            executable: binary.path,
            arguments: [
                "test",
                "--project", "App.xcodeproj",
                "--scheme", "AppTests",
                "--coverage",
                "--coverage-format", "lcov",
            ]
        )
        #expect(output.exitCode == SimphonyExitCode.invalidConfiguration.rawValue)
        #expect(output.stderrString.contains("Invalid coverage format"))
    }
}
