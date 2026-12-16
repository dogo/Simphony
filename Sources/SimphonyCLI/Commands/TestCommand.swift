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

            let discovery = try DiscoveryService().discoverProvisional(
                container: config.container,
                scheme: config.scheme
            )

            let catalog = try await SimctlClient().loadCatalog()

            let plan = try ExecutionPlanner().plan(
                discovery: discovery,
                catalog: catalog,
                configuration: config
            )

            if config.dryRun {
                print(PlanMatrixFormatter().format(plan))
                print("")
                print("Planned xcodebuild commands (dry-run):")
                for group in plan.groups {
                    let containerFlag = switch config.container {
                    case let .project(path): "-project \"\(path)\""
                    case let .workspace(path): "-workspace \"\(path)\""
                    }
                    print("  xcodebuild test-without-building \(containerFlag) -scheme \"\(config.scheme)\" -configuration \"\(config.buildConfiguration)\" -destination \"id=\(group.deviceUDID)\" # \(group.testIdentifiers.count) test(s)")
                }

                let exitCode = plan.plannedExitCode
                if exitCode != .success {
                    throw ExitCode(exitCode.rawValue)
                }
                return
            }

            CLIErrorPrinter.writeStderr("Live execution in 'simphony test' is scheduled for Milestone 4 (use 'simphony plan' or 'simphony test --dry-run' for planning).")
            throw ExitCode(SimphonyExitCode.executionFailure.rawValue)
        } catch let exitCode as ExitCode {
            throw exitCode
        } catch {
            throw CLIErrorPrinter.mapAndReport(error)
        }
    }
}
