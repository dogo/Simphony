import ArgumentParser
import Foundation
import SimphonyCore

struct TestCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "test",
        abstract: "Discover, plan, and execute Swift Testing tests across Apple simulator runtimes."
    )

    @OptionGroup var options: SharedExecutionOptions

    func run() async throws {
        do {
            let config = try ConfigurationLoader().load(
                yamlFilePath: options.config,
                overrides: options.makeOverrides()
            )

            if config.dryRun {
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
                let plan = try ExecutionPlanner().plan(
                    discovery: discovery,
                    catalog: catalog,
                    configuration: config,
                    eligibleDeviceUDIDs: eligibility?.compatibleSimulatorUDIDs
                )

                print(PlanMatrixFormatter().format(plan))
                print("")
                print("Planned xcodebuild commands (dry-run):")
                if let primary = plan.groups.last {
                    let buildArgs = XcodebuildCommandBuilder.buildForTestingArguments(
                        container: config.container,
                        scheme: config.scheme,
                        configuration: config.buildConfiguration,
                        derivedDataPath: "\(config.outputDirectory)/tmp/DerivedData",
                        destinationUDID: primary.deviceUDID
                    )
                    print("  xcodebuild " + buildArgs.joined(separator: " "))
                }
                for group in plan.groups {
                    let slug = XcodebuildCommandBuilder.runtimeSlug(for: group.runtimeVersion)
                    let args = XcodebuildCommandBuilder.testWithoutBuildingArguments(
                        container: config.container,
                        scheme: config.scheme,
                        configuration: config.buildConfiguration,
                        derivedDataPath: "\(config.outputDirectory)/tmp/DerivedData",
                        destinationUDID: group.deviceUDID,
                        onlyTestingResponseFile: "\(config.outputDirectory)/tmp/only-\(slug).txt",
                        resultBundlePath: "\(config.outputDirectory)/xcresults/\(slug).xcresult"
                    )
                    print("  xcodebuild " + args.joined(separator: " ") + " # \(group.testIdentifiers.count) test(s)")
                }

                let exitCode = plan.plannedExitCode
                if exitCode != .success {
                    throw ExitCode(exitCode.rawValue)
                }
                return
            }

            let outcome = try await XcodebuildExecutor().execute(configuration: config)
            print(
                ConsoleReportFormatter().format(
                    outcome.report,
                    outputDirectory: outcome.outputDirectory
                )
            )

            if outcome.exitCode != .success {
                throw ExitCode(outcome.exitCode.rawValue)
            }
        } catch let exitCode as ExitCode {
            throw exitCode
        } catch {
            throw CLIErrorPrinter.mapAndReport(error)
        }
    }
}
