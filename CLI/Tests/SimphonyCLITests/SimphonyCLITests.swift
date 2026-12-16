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

    @Test("Prints version 0.1.0 and exits 0")
    func printsVersion() async throws {
        let binary = try Self.findSimphonyBinary()
        let output = try await SystemProcessRunner().run(
            executable: binary.path,
            arguments: ["--version"]
        )
        #expect(output.exitCode == 0)
        #expect(output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "0.1.0")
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
}
