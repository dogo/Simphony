import ArgumentParser
import Foundation
import SimphonyCore

struct SharedExecutionOptions: ParsableArguments {
    @Option(name: .long, help: "Path to the .xcodeproj file (mutually exclusive with --workspace and --package).")
    var project: String?

    @Option(name: .long, help: "Path to the .xcworkspace file (mutually exclusive with --project and --package).")
    var workspace: String?

    @Option(name: .long, help: "Path to a Swift package directory or Package.swift (mutually exclusive with --project and --workspace).")
    var package: String?

    @Option(name: .long, help: "Xcode scheme to discover and test (optional for Swift packages; auto-inferred if omitted).")
    var scheme: String?

    @Option(name: .long, help: "Build configuration (default: Debug).")
    var configuration: String?

    @Option(name: .long, help: "Preferred simulator device model (e.g. 'iPhone 17').")
    var device: String?

    @Option(name: .long, help: "Restrict execution to specific runtime versions (repeatable or comma-separated).")
    var runtime: [String] = []

    @Option(name: .long, help: "Runtime version for tests without a .runtime(...) trait.")
    var defaultRuntime: String?

    @Option(name: .long, help: "Maximum number of concurrent simulator destinations (default: 1).")
    var parallel: Int?

    @Option(name: .long, help: "Directory for reports, plan.json, logs, and xcresults.")
    var output: String?

    @Option(name: .long, help: "Report formats (comma-separated: console,json,junit).")
    var report: [String] = []

    @Option(name: .long, help: "Include only matching targets, suites, or test identifiers (repeatable).")
    var onlyTesting: [String] = []

    @Option(name: .long, help: "Exclude matching targets, suites, or test identifiers (repeatable).")
    var skipTesting: [String] = []

    @Option(name: .long, help: "Policy when a required runtime is missing: fail or skip (default: fail).")
    var missingRuntime: String?

    @Option(name: .long, help: "Path to simphony.yml configuration file.")
    var config: String?

    @Flag(name: .long, help: "Enable verbose diagnostic output.")
    var verbose = false

    @Flag(name: .long, help: "Display execution plan and commands without executing tests.")
    var dryRun = false

    @Flag(name: .long, help: "Rebuild test products per simulator destination instead of reusing a single build.")
    var noReuseBuild = false

    @Option(name: .long, help: "Directory where Swift packages are cloned, kept between runs (default: a fresh directory per run).")
    var sourcePackagesPath: String?

    func makeOverrides(
        coverageEnabled: Bool = false,
        coverageFormats: [String]? = nil
    ) -> CLIConfigurationOverrides {
        let splitRuntimes = runtime
            .flatMap { $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) } }
            .filter { !$0.isEmpty }

        let splitReports: [String]? = report.isEmpty
            ? nil
            : report
            .flatMap { $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) } }
            .filter { !$0.isEmpty }

        let splitCoverageFormats: [String]? = if let coverageFormats, !coverageFormats.isEmpty {
            coverageFormats
                .flatMap { $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) } }
                .filter { !$0.isEmpty }
        } else {
            nil
        }

        return CLIConfigurationOverrides(
            projectPath: project,
            workspacePath: workspace,
            packagePath: package,
            scheme: scheme,
            configuration: configuration,
            requestedDevice: device,
            runtimeFilters: splitRuntimes,
            defaultRuntime: defaultRuntime,
            parallelism: parallel,
            outputDirectory: output,
            reportFormats: splitReports,
            coverageEnabled: coverageEnabled,
            coverageFormats: splitCoverageFormats,
            onlyTesting: onlyTesting,
            skipTesting: skipTesting,
            missingRuntime: missingRuntime,
            reuseBuild: noReuseBuild ? false : nil,
            sourcePackagesPath: sourcePackagesPath,
            verbose: verbose,
            dryRun: dryRun
        )
    }
}

enum ShellQuoter {
    static func quote(_ argument: String) -> String {
        guard !argument.isEmpty else { return "''" }
        let safeCharacters = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./:@%+=,-"
        )
        if argument.unicodeScalars.allSatisfy({ safeCharacters.contains($0) }) {
            return argument
        }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func formatCommand(_ executable: String, arguments: [String]) -> String {
        ([executable] + arguments).map(quote).joined(separator: " ")
    }
}

enum CLIErrorPrinter {
    static func writeStderr(_ message: String) {
        let data = Data((message + "\n").utf8)
        FileHandle.standardError.write(data)
    }

    static func mapAndReport(_ error: Error) -> ExitCode {
        switch error {
        case is CancellationError:
            writeStderr("Interrupted.")
            return ExitCode(SimphonyExitCode.interrupted.rawValue)
        case let configError as ConfigurationError:
            writeStderr("Configuration error: \(configError.description)")
            return ExitCode(SimphonyExitCode.invalidConfiguration.rawValue)
        case let discoveryError as DiscoveryError:
            writeStderr("Discovery error: \(discoveryError.description)")
            return ExitCode(SimphonyExitCode.discoveryFailure.rawValue)
        case let simctlError as SimctlError:
            writeStderr("Simulator error: \(simctlError.description)")
            return ExitCode(SimphonyExitCode.runtimeUnavailable.rawValue)
        case let lockError as OutputDirectoryLockError:
            writeStderr("Lock error: \(lockError.description)")
            return ExitCode(SimphonyExitCode.executionFailure.rawValue)
        default:
            writeStderr("Error: \(error.localizedDescription)")
            return ExitCode(SimphonyExitCode.executionFailure.rawValue)
        }
    }
}
