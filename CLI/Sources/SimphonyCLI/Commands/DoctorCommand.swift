import ArgumentParser
import Foundation
import SimphonyCore

struct DoctorCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Validate Xcode, simctl, installed iOS runtimes, simulators, and configuration."
    )

    @Option(name: .long, help: "Optional path to simphony.yml to validate.")
    var config: String?

    func run() async throws {
        let runner = SystemProcessRunner()
        var hasFailure = false

        print("Simphony Doctor")
        print("---------------")

        do {
            let xcodeOut = try await runner.run(executable: "/usr/bin/xcodebuild", arguments: ["-version"])
            if xcodeOut.exitCode == 0 {
                let versionSummary = xcodeOut.stdoutString
                    .split(separator: "\n")
                    .map(String.init)
                    .joined(separator: " / ")
                print("[OK] Xcode: \(versionSummary)")
            } else {
                print("[FAIL] xcodebuild returned exit code \(xcodeOut.exitCode)")
                hasFailure = true
            }
        } catch {
            print("[FAIL] xcodebuild unavailable: \(error.localizedDescription)")
            hasFailure = true
        }

        do {
            let catalog = try await SimctlClient(processRunner: runner).loadCatalog()
            let availableRuntimes = catalog.runtimes.filter(\.isAvailable)
            if availableRuntimes.isEmpty {
                print("[FAIL] No available iOS simulator runtimes installed.")
                hasFailure = true
            } else {
                print("[OK] Installed iOS runtimes (\(availableRuntimes.count)):")
                let selector = SimulatorSelector()
                for runtime in availableRuntimes {
                    if let device = selector.selectDevice(for: runtime, in: catalog) {
                        print("  - \(runtime.name) (\(runtime.version)): default simulator \(device.name) [\(device.udid)]")
                    } else {
                        print("  - \(runtime.name) (\(runtime.version)): [WARN] no compatible iPhone simulator available")
                    }
                }
            }
        } catch {
            print("[FAIL] simctl unavailable: \(error.localizedDescription)")
            hasFailure = true
        }

        let configPath = config ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("simphony.yml")
            .path

        if FileManager.default.fileExists(atPath: configPath) {
            do {
                let loaded = try ConfigurationLoader().load(yamlFilePath: configPath)
                print("[OK] Configuration: \(configPath) (scheme: \(loaded.scheme))")
            } catch {
                print("[FAIL] Configuration \(configPath): \(error)")
                hasFailure = true
            }
        } else if config != nil {
            print("[FAIL] Configuration file not found at \(configPath)")
            hasFailure = true
        } else {
            print("[INFO] No simphony.yml found in current directory.")
        }

        if hasFailure {
            throw ExitCode(SimphonyExitCode.runtimeUnavailable.rawValue)
        }
    }
}
