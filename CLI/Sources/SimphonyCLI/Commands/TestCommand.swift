import ArgumentParser
import Darwin
import Dispatch
import Foundation
import SimphonyCore

struct TestCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "test",
        abstract: "Discover, plan, and execute Swift Testing tests across Apple simulator runtimes."
    )

    @OptionGroup var options: SharedExecutionOptions

    @Flag(
        name: .long,
        help: "Collect and merge code coverage across all executed runtimes."
    )
    var coverage = false

    @Option(
        name: .long,
        help: "Coverage report formats (comma-separated: json,cobertura)."
    )
    var coverageFormat: [String] = []

    func run() async throws {
        do {
            let config = try ConfigurationLoader().load(
                yamlFilePath: options.config,
                overrides: options.makeOverrides(
                    coverageEnabled: coverage,
                    coverageFormats: coverageFormat.isEmpty ? nil : coverageFormat
                )
            )

            if config.verbose {
                CLIErrorPrinter.writeStderr(
                    "[simphony] Scheme: \(config.scheme) (\(config.buildConfiguration)), output: \(config.outputDirectory), parallelism: \(config.parallelism), reuseBuild: \(config.reuseBuild), coverage: \(config.coverage.enabled)"
                )
            }

            if config.dryRun {
                try await runDryRun(config: config)
                return
            }

            let outcome = try await executeWithSignalHandling(configuration: config)

            if config.reportFormats.contains(.console) {
                print(
                    ConsoleReportFormatter().format(
                        outcome.report,
                        outputDirectory: outcome.outputDirectory
                    )
                )
            } else if config.verbose {
                CLIErrorPrinter.writeStderr(
                    "[simphony] Console output suppressed by --report; artifacts written to \(outcome.outputDirectory) (exit code \(outcome.exitCode.rawValue))."
                )
            }

            if outcome.exitCode != .success {
                throw ExitCode(outcome.exitCode.rawValue)
            }
        } catch let exitCode as ExitCode {
            throw exitCode
        } catch {
            throw CLIErrorPrinter.mapAndReport(error)
        }
    }

    private func runDryRun(config: SimphonyConfiguration) async throws {
        let discovery = try DiscoveryService().discoverProvisional(
            container: config.container,
            scheme: config.scheme
        )
        let catalog = try await SimctlClient().loadCatalog()
        let eligibility = try? await SchemeDestinationResolver().eligibleDestinations(
            container: config.container,
            scheme: config.scheme,
            configuration: config.buildConfiguration
        )
        if eligibility == nil {
            CLIErrorPrinter.writeStderr(
                "[simphony] Warning: could not determine scheme destination eligibility from 'xcodebuild -showdestinations'; falling back to simctl catalog."
            )
        }
        let plan = try ExecutionPlanner().plan(
            discovery: discovery,
            catalog: catalog,
            configuration: config,
            eligibleDeviceUDIDs: eligibility?.compatibleSimulatorUDIDs
        )

        print(PlanMatrixFormatter().format(plan))
        print("")
        print("Planned xcodebuild commands (dry-run):")

        let showDestArgs = ["-showdestinations"]
            + XcodebuildCommandBuilder.containerArguments(for: config.container)
            + ["-scheme", config.scheme, "-configuration", config.buildConfiguration]
        print("  " + ShellQuoter.formatCommand("xcodebuild", arguments: showDestArgs))

        let sharedDD = "\(config.outputDirectory)/tmp/DerivedData"
        let sourcePackagesDir = config.sourcePackagesPath ?? "\(config.outputDirectory)/tmp/SourcePackages"
        let primaryUDID = plan.groups.last?.deviceUDID
        if let primaryUDID {
            let buildArgs = XcodebuildCommandBuilder.buildForTestingArguments(
                container: config.container,
                scheme: config.scheme,
                configuration: config.buildConfiguration,
                derivedDataPath: sharedDD,
                destinationUDID: primaryUDID,
                enableCodeCoverage: config.coverage.enabled,
                clonedSourcePackagesDirPath: sourcePackagesDir
            )
            print("  " + ShellQuoter.formatCommand("xcodebuild", arguments: buildArgs))

            let enumArgs = XcodebuildCommandBuilder.enumerateTestsArguments(
                container: config.container,
                scheme: config.scheme,
                configuration: config.buildConfiguration,
                derivedDataPath: sharedDD,
                destinationUDID: primaryUDID,
                outputPath: "\(config.outputDirectory)/tmp/enumeration.json",
                clonedSourcePackagesDirPath: sourcePackagesDir
            )
            print("  " + ShellQuoter.formatCommand("xcodebuild", arguments: enumArgs))
        }

        var plannedXCResultPaths: [String] = []
        for group in plan.groups {
            let slug = XcodebuildCommandBuilder.runtimeSlug(for: group.runtimeVersion)
            let groupDD: String
            if !config.reuseBuild, group.deviceUDID != primaryUDID {
                groupDD = "\(config.outputDirectory)/tmp/DerivedData-\(slug)"
                let rebuildArgs = XcodebuildCommandBuilder.buildForTestingArguments(
                    container: config.container,
                    scheme: config.scheme,
                    configuration: config.buildConfiguration,
                    derivedDataPath: groupDD,
                    destinationUDID: group.deviceUDID,
                    enableCodeCoverage: config.coverage.enabled,
                    clonedSourcePackagesDirPath: sourcePackagesDir
                )
                print("  " + ShellQuoter.formatCommand("xcodebuild", arguments: rebuildArgs))
                let reEnumArgs = XcodebuildCommandBuilder.enumerateTestsArguments(
                    container: config.container,
                    scheme: config.scheme,
                    configuration: config.buildConfiguration,
                    derivedDataPath: groupDD,
                    destinationUDID: group.deviceUDID,
                    outputPath: "\(config.outputDirectory)/tmp/enumeration-\(slug).json",
                    clonedSourcePackagesDirPath: sourcePackagesDir
                )
                print("  " + ShellQuoter.formatCommand("xcodebuild", arguments: reEnumArgs))
            } else if config.parallelism > 1 || !config.reuseBuild {
                groupDD = "\(config.outputDirectory)/tmp/run-\(slug)-DerivedData"
            } else {
                groupDD = sharedDD
            }

            let xcresultPath = "\(config.outputDirectory)/xcresults/\(slug).xcresult"
            plannedXCResultPaths.append(xcresultPath)

            let args = XcodebuildCommandBuilder.testWithoutBuildingArguments(
                container: config.container,
                scheme: config.scheme,
                configuration: config.buildConfiguration,
                derivedDataPath: groupDD,
                destinationUDID: group.deviceUDID,
                onlyTestingResponseFile: "\(config.outputDirectory)/tmp/only-\(slug).txt",
                resultBundlePath: xcresultPath,
                enableCodeCoverage: config.coverage.enabled,
                clonedSourcePackagesDirPath: sourcePackagesDir
            )
            print("  " + ShellQuoter.formatCommand("xcodebuild", arguments: args) + " # \(group.testIdentifiers.count) test(s)")
        }

        if plannedXCResultPaths.count >= 2 {
            let mergeArgs = XcodebuildCommandBuilder.xcresultMergeArguments(
                inputPaths: plannedXCResultPaths,
                outputPath: "\(config.outputDirectory)/xcresults/combined.xcresult"
            )
            print("  " + ShellQuoter.formatCommand("xcrun", arguments: mergeArgs))
        }

        let exitCode = plan.plannedExitCode
        if exitCode != .success {
            throw ExitCode(exitCode.rawValue)
        }
    }

    private func executeWithSignalHandling(configuration: SimphonyConfiguration) async throws -> ExecutionOutcome {
        let logger: (@Sendable (String) -> Void)? = if configuration.verbose {
            { @Sendable message in CLIErrorPrinter.writeStderr(message) }
        } else {
            nil
        }
        let executor = XcodebuildExecutor(verboseLogger: logger)

        let task = Task {
            try await executor.execute(configuration: configuration)
        }

        signal(SIGINT, SIG_IGN)
        let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global(qos: .userInitiated))
        sigintSource.setEventHandler {
            task.cancel()
        }
        sigintSource.resume()
        defer {
            sigintSource.cancel()
            signal(SIGINT, SIG_DFL)
        }

        return try await task.value
    }
}
