import ArgumentParser
import Foundation
import SimphonyCore

struct PlanCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "plan",
        abstract: "Discover tests and generate the runtime execution matrix without building or running tests."
    )

    @OptionGroup var options: SharedExecutionOptions

    @Flag(name: .long, help: "Print plan as JSON instead of a formatted table.")
    var json = false

    func run() async throws {
        do {
            let config = try ConfigurationLoader().load(
                yamlFilePath: options.config,
                overrides: options.makeOverrides()
            )

            if config.verbose {
                CLIErrorPrinter.writeStderr(
                    "[simphony] Planning scheme '\(config.scheme)' (\(config.buildConfiguration))..."
                )
            }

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
            if let eligibility {
                if config.verbose {
                    CLIErrorPrinter.writeStderr(
                        "[simphony] Eligible simulator destinations for scheme: \(eligibility.compatibleSimulatorUDIDs.count)"
                    )
                }
            } else {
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

            if config.outputDirectoryExplicitlyConfigured {
                let outputURL = URL(fileURLWithPath: config.outputDirectory, isDirectory: true).standardizedFileURL
                try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
                let outputLock = try OutputDirectoryLock.acquire(in: outputURL)
                defer { outputLock.release() }
                let planPath = outputURL.appendingPathComponent("plan.json")
                try plan.encodePrettyJSON().write(to: planPath, options: .atomic)
                if config.verbose {
                    CLIErrorPrinter.writeStderr("[simphony] Wrote plan to \(planPath.path)")
                }
            }

            if json {
                let jsonData = try plan.encodePrettyJSON()
                if let output = String(bytes: jsonData, encoding: .utf8) {
                    print(output)
                }
            } else {
                print(PlanMatrixFormatter().format(plan))
            }

            let exitCode = plan.plannedExitCode
            if exitCode != .success {
                throw ExitCode(exitCode.rawValue)
            }
        } catch let exitCode as ExitCode {
            throw exitCode
        } catch {
            throw CLIErrorPrinter.mapAndReport(error)
        }
    }
}
