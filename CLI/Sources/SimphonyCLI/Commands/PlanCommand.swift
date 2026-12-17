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

            if let outputDir = options.output {
                let outputURL = URL(fileURLWithPath: outputDir, isDirectory: true)
                try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
                let planPath = outputURL.appendingPathComponent("plan.json")
                try plan.encodePrettyJSON().write(to: planPath)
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
