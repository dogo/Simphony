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

    @Option(name: .long, help: "Optional path to a Swift package directory or Package.swift to validate.")
    var package: String?

    func run() async throws {
        let runner = SystemProcessRunner()
        var exitCodes: [SimphonyExitCode] = []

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

                let helpOut = try? await runner.run(executable: "/usr/bin/xcodebuild", arguments: ["-help"])
                if let helpOut, helpOut.stdoutString.contains("-enumerate-tests") || helpOut.stderrString.contains("-enumerate-tests") {
                    print("[OK] xcodebuild supports -enumerate-tests")
                } else {
                    print("[FAIL] xcodebuild does not advertise -enumerate-tests support (Xcode 16+ required)")
                    exitCodes.append(.runtimeUnavailable)
                }
            } else {
                print("[FAIL] xcodebuild returned exit code \(xcodeOut.exitCode)")
                exitCodes.append(.runtimeUnavailable)
            }
        } catch {
            print("[FAIL] xcodebuild unavailable: \(error.localizedDescription)")
            exitCodes.append(.runtimeUnavailable)
        }

        do {
            let swiftOut = try await runner.run(executable: "/usr/bin/swift", arguments: ["--version"])
            if swiftOut.exitCode == 0 {
                let firstLine = swiftOut.stdoutString
                    .split(whereSeparator: \.isNewline)
                    .first
                    .map(String.init) ?? "available"
                print("[OK] Swift: \(firstLine)")
            } else {
                print("[FAIL] swift returned exit code \(swiftOut.exitCode)")
                exitCodes.append(.runtimeUnavailable)
            }
        } catch {
            print("[FAIL] swift unavailable: \(error.localizedDescription)")
            exitCodes.append(.runtimeUnavailable)
        }

        do {
            let catalog = try await SimctlClient(processRunner: runner).loadCatalog()
            let availableRuntimes = catalog.runtimes.filter(\.isAvailable)
            if availableRuntimes.isEmpty {
                print("[FAIL] No available iOS simulator runtimes installed.")
                exitCodes.append(.runtimeUnavailable)
            } else {
                print("[OK] Installed iOS runtimes (\(availableRuntimes.count)):")
                let selector = SimulatorSelector()
                var usableRuntimeCount = 0
                for runtime in availableRuntimes {
                    if let device = selector.selectDevice(for: runtime, in: catalog) {
                        usableRuntimeCount += 1
                        print("  - \(runtime.name) (\(runtime.version)): default simulator \(device.name) [\(device.udid)]")
                    } else {
                        print("  - \(runtime.name) (\(runtime.version)): [FAIL] no compatible simulator device available")
                        exitCodes.append(.runtimeUnavailable)
                    }
                }
                if usableRuntimeCount == 0 {
                    print("[FAIL] No iOS runtime has a compatible simulator device.")
                    exitCodes.append(.runtimeUnavailable)
                }
            }
        } catch {
            print("[FAIL] simctl unavailable: \(error.localizedDescription)")
            exitCodes.append(.runtimeUnavailable)
        }

        let cwd = FileManager.default.currentDirectoryPath
        let configPath = config ?? URL(fileURLWithPath: cwd)
            .appendingPathComponent("simphony.yml")
            .path

        if FileManager.default.fileExists(atPath: configPath) {
            do {
                let loaded = try ConfigurationLoader().load(
                    yamlFilePath: configPath,
                    workingDirectory: cwd,
                    overrides: CLIConfigurationOverrides(packagePath: package)
                )
                if case let .package(pkgPath) = loaded.container {
                    let resolved = try ProjectResolver().resolve(
                        container: loaded.container,
                        scheme: loaded.scheme
                    )
                    let targetSummary = resolved.testTargets.map(\.name).joined(separator: ", ")
                    print("[OK] Configuration: \(configPath) (package: \(pkgPath), scheme: \(loaded.scheme), test targets: \(targetSummary))")
                } else {
                    print("[OK] Configuration: \(configPath) (scheme: \(loaded.scheme))")
                }
            } catch let discoveryError as DiscoveryError {
                print("[FAIL] Swift package discovery (\(configPath)): \(discoveryError.description)")
                exitCodes.append(.discoveryFailure)
            } catch {
                print("[FAIL] Configuration \(configPath): \(error)")
                exitCodes.append(.invalidConfiguration)
            }
        } else if config != nil {
            print("[FAIL] Configuration file not found at \(configPath)")
            exitCodes.append(.invalidConfiguration)
        } else if let package {
            validateSwiftPackage(at: package, exitCodes: &exitCodes)
        } else if let detectedPackage = SwiftPackageInspector.autoDetectPackageDirectory(in: cwd) {
            validateSwiftPackage(at: detectedPackage, exitCodes: &exitCodes, autoDetected: true)
        } else {
            print("[INFO] No simphony.yml or standalone Package.swift found in current directory.")
        }

        let finalCode = SimphonyExitCode.resolve(exitCodes)
        if finalCode != .success {
            throw ExitCode(finalCode.rawValue)
        }
    }

    private func validateSwiftPackage(
        at packagePath: String,
        exitCodes: inout [SimphonyExitCode],
        autoDetected: Bool = false
    ) {
        let label = autoDetected ? "Swift package detected" : "Swift package"
        do {
            let description = try SwiftPackageInspector().inspect(packagePath: packagePath)
            let resolvedDir = SwiftPackageInspector.resolveStandardizedPackageDirectory(packagePath)
            let testTargetNames = description.testTargets.map(\.name).sorted()
            if testTargetNames.isEmpty, autoDetected {
                print("[INFO] \(label): \(resolvedDir) has no test targets.")
            } else if testTargetNames.isEmpty {
                print("[FAIL] \(label): \(resolvedDir) (scheme: \(description.defaultTestableSchemeName)) has no test targets.")
                exitCodes.append(.discoveryFailure)
            } else {
                print("[OK] \(label): \(resolvedDir) (scheme: \(description.defaultTestableSchemeName), test targets: \(testTargetNames.joined(separator: ", ")))")
            }
        } catch {
            print("[FAIL] \(label) '\(packagePath)': \(error)")
            exitCodes.append(.discoveryFailure)
        }
    }
}
