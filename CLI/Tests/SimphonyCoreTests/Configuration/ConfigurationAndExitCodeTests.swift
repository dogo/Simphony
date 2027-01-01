import Foundation
import SimphonyCore
import SimphonyModel
import Testing

private struct StubPackageDescriber: SwiftPackageDescribing {
    let description: SwiftPackageDescription

    func describe(packageDirectory: String) throws -> SwiftPackageDescription {
        description
    }
}

@Suite("Configuration & Exit Code Precedence")
struct ConfigurationAndExitCodeTests {
    private let loader = ConfigurationLoader()

    @Test("Applies CLI > YAML > defaults precedence")
    func precedenceOrder() throws {
        let yaml = """
        version: 1
        project:
          workspace: App.xcworkspace
          scheme: YAMLScheme
          configuration: Release
        runtime:
          default: "26.0"
          missing: skip
          selection: latest-patch
        simulator:
          preferredDevices:
            - iPhone 17
            - iPhone 16
        execution:
          parallelism: 2
          reuseBuild: false
          sourcePackagesPath: .cache/yaml-spm
        report:
          formats: [json]
          output: .custom/out
        """

        let overrides = CLIConfigurationOverrides(
            projectPath: "Override.xcodeproj",
            scheme: "CLIScheme",
            requestedDevice: "iPhone 15 Pro",
            runtimeFilters: ["27.3"],
            parallelism: 4,
            missingRuntime: "fail",
            sourcePackagesPath: ".cache/cli-spm"
        )

        let config = try loader.resolve(yamlString: yaml, overrides: overrides)
        #expect(config.container == .project("Override.xcodeproj"))
        #expect(config.scheme == "CLIScheme")
        #expect(config.buildConfiguration == "Release")
        #expect(config.defaultRuntime == .iOS(26, 0))
        #expect(config.runtimeFilters == [.iOS(27, 3)])
        #expect(config.missingRuntimePolicy == .fail)
        #expect(config.requestedDevice == "iPhone 15 Pro")
        #expect(config.preferredDevices == ["iPhone 17", "iPhone 16"])
        #expect(config.parallelism == 4)
        #expect(config.reuseBuild == false)
        #expect(config.reportFormats == [.json])
        #expect(config.outputDirectory == ".custom/out")
        #expect(config.sourcePackagesPath == ".cache/cli-spm")
        #expect(try loader.resolve(yamlString: yaml).sourcePackagesPath == ".cache/yaml-spm")
    }

    @Test("Rejects mutually exclusive project and workspace, bad versions, and unsupported schema")
    func validationErrors() {
        #expect(throws: ConfigurationError.mutuallyExclusiveProjectAndWorkspace) {
            try loader.resolve(
                yamlString: nil,
                overrides: CLIConfigurationOverrides(
                    projectPath: "A.xcodeproj",
                    workspacePath: "B.xcworkspace",
                    scheme: "Tests"
                )
            )
        }

        #expect(throws: ConfigurationError.missingScheme) {
            try loader.resolve(
                yamlString: nil,
                overrides: CLIConfigurationOverrides(projectPath: "A.xcodeproj")
            )
        }

        #expect(throws: ConfigurationError.unsupportedConfigVersion(2)) {
            try loader.resolve(
                yamlString: "version: 2\nproject:\n  project: A.xcodeproj\n  scheme: Tests\n"
            )
        }

        #expect(throws: ConfigurationError.invalidParallelism(0)) {
            try loader.resolve(
                yamlString: nil,
                overrides: CLIConfigurationOverrides(
                    projectPath: "A.xcodeproj",
                    scheme: "Tests",
                    parallelism: 0
                )
            )
        }

        #expect(throws: ConfigurationError.invalidRuntimeVersion("18.2.3.4")) {
            try RuntimeVersionParser.parse("18.2.3.4")
        }

        #expect(throws: ConfigurationError.invalidRuntimeVersion("18.x")) {
            try RuntimeVersionParser.parse("18.x")
        }
    }

    @Test("Parses integer-component runtime version strings")
    func parsesRuntimeVersions() throws {
        #expect(try RuntimeVersionParser.parse("18") == .iOS(18))
        #expect(try RuntimeVersionParser.parse("18.2") == .iOS(18, 2))
        #expect(try RuntimeVersionParser.parse("18.2.1") == .iOS(18, 2, 1))
        #expect(try RuntimeVersionParser.parse("iOS 27.3") == .iOS(27, 3))
    }

    @Test("Resolves exit code precedence deterministically: 130 > 2 > 6 > 3 > 4 > 5 > 7 > 1 > 8 > 0")
    func exitCodePrecedence() {
        #expect(SimphonyExitCode.resolve([]) == .success)
        #expect(SimphonyExitCode.resolve([.incompleteCoverage, .testFailure]) == .testFailure)
        #expect(SimphonyExitCode.resolve([.testFailure, .reportingFailure]) == .reportingFailure)
        #expect(SimphonyExitCode.resolve([.reportingFailure, .executionFailure]) == .executionFailure)
        #expect(SimphonyExitCode.resolve([.executionFailure, .buildFailure]) == .buildFailure)
        #expect(SimphonyExitCode.resolve([.buildFailure, .runtimeUnavailable]) == .runtimeUnavailable)
        #expect(SimphonyExitCode.resolve([.runtimeUnavailable, .discoveryFailure]) == .discoveryFailure)
        #expect(SimphonyExitCode.resolve([.discoveryFailure, .invalidConfiguration]) == .invalidConfiguration)
        #expect(SimphonyExitCode.resolve([.invalidConfiguration, .interrupted]) == .interrupted)
    }

    @Test("Resolves coverage configuration with CLI > YAML > defaults precedence and validates formats")
    func coverageConfigurationResolution() throws {
        let defaultConfig = try loader.resolve(
            yamlString: nil,
            overrides: CLIConfigurationOverrides(projectPath: "A.xcodeproj", scheme: "Tests")
        )
        #expect(defaultConfig.coverage.enabled == false)
        #expect(defaultConfig.coverage.formats == [.json, .cobertura])

        let yaml = """
        version: 1
        project:
          project: A.xcodeproj
          scheme: Tests
        coverage:
          enabled: true
          formats:
            - cobertura
        """

        let fromYAML = try loader.resolve(yamlString: yaml)
        #expect(fromYAML.coverage.enabled == true)
        #expect(fromYAML.coverage.formats == [.cobertura])

        let yamlWithFormats = try loader.resolve(
            yamlString: yaml,
            overrides: CLIConfigurationOverrides(
                coverageFormats: ["json", "COBERTURA", "json"]
            )
        )
        #expect(yamlWithFormats.coverage.enabled == true)
        #expect(yamlWithFormats.coverage.formats == [.json, .cobertura])

        let cliEnabled = try loader.resolve(
            yamlString: nil,
            overrides: CLIConfigurationOverrides(
                projectPath: "A.xcodeproj",
                scheme: "Tests",
                coverageEnabled: true
            )
        )
        #expect(cliEnabled.coverage.enabled == true)
        #expect(cliEnabled.coverage.formats == [.json, .cobertura])

        #expect(throws: ConfigurationError.invalidCoverageFormat("lcov")) {
            try loader.resolve(
                yamlString: nil,
                overrides: CLIConfigurationOverrides(
                    projectPath: "A.xcodeproj",
                    scheme: "Tests",
                    coverageEnabled: true,
                    coverageFormats: ["lcov"]
                )
            )
        }
    }

    @Test("Supports --package, project.package in YAML, normalization, mutual exclusivity, auto-detection, and scheme inference")
    func packageConfigurationResolution() throws {
        let tempPkg = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-cfg-pkg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempPkg, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempPkg) }
        try Data("// swift-tools-version: 6.0\n".utf8).write(to: tempPkg.appendingPathComponent("Package.swift"))

        let stubLoader = ConfigurationLoader(
            packageInspector: SwiftPackageInspector(
                describer: StubPackageDescriber(
                    description: SwiftPackageDescription(
                        name: "DemoKit",
                        path: tempPkg.standardizedFileURL.path,
                        products: [SwiftPackageProduct(name: "DemoKit", targets: ["DemoKit"])],
                        targets: []
                    )
                )
            )
        )

        // YAML project.package with Package.swift path normalizes and infers default scheme when omitted.
        let yaml = """
        version: 1
        project:
          package: \(tempPkg.appendingPathComponent("Package.swift").path)
        """
        let fromYAML = try stubLoader.resolve(yamlString: yaml)
        #expect(fromYAML.container == .package(tempPkg.path))
        #expect(fromYAML.scheme == "DemoKit")

        // CLI --package overrides YAML workspace and respects explicit --scheme.
        let yamlWithWorkspace = """
        version: 1
        project:
          workspace: Legacy.xcworkspace
          scheme: LegacyTests
        """
        let overridden = try stubLoader.resolve(
            yamlString: yamlWithWorkspace,
            overrides: CLIConfigurationOverrides(
                packagePath: "Packages/Kit/Package.swift",
                scheme: "CustomKitScheme"
            )
        )
        #expect(overridden.container == .package("Packages/Kit"))
        #expect(overridden.scheme == "CustomKitScheme")

        // A YAML scheme written for a workspace does not leak into --package; one without a container still applies.
        let inferred = try stubLoader.resolve(
            yamlString: yamlWithWorkspace,
            overrides: CLIConfigurationOverrides(packagePath: tempPkg.path)
        )
        #expect(inferred.scheme == "DemoKit")
        let schemeOnlyYAML = try stubLoader.resolve(
            yamlString: "version: 1\nproject:\n  scheme: SharedScheme\n",
            overrides: CLIConfigurationOverrides(packagePath: tempPkg.path)
        )
        #expect(schemeOnlyYAML.scheme == "SharedScheme")

        // Automatic Package.swift detection when running in a standalone package directory.
        let autoDetected = try stubLoader.load(workingDirectory: tempPkg.path)
        #expect(autoDetected.container == .package(tempPkg.standardizedFileURL.path))
        #expect(autoDetected.scheme == "DemoKit")

        // Mutual exclusivity checks at CLI and YAML levels.
        #expect(throws: ConfigurationError.mutuallyExclusiveProjectAndWorkspace) {
            try stubLoader.resolve(
                yamlString: nil,
                overrides: CLIConfigurationOverrides(
                    projectPath: "App.xcodeproj",
                    packagePath: "MyPkg",
                    scheme: "MyPkg"
                )
            )
        }
        #expect(throws: ConfigurationError.mutuallyExclusiveProjectAndWorkspace) {
            try stubLoader.resolve(
                yamlString: nil,
                overrides: CLIConfigurationOverrides(
                    workspacePath: "App.xcworkspace",
                    packagePath: "MyPkg",
                    scheme: "MyPkg"
                )
            )
        }
        #expect(throws: ConfigurationError.mutuallyExclusiveProjectAndWorkspace) {
            try stubLoader.resolve(
                yamlString: "version: 1\nproject:\n  project: App.xcodeproj\n  package: MyPkg\n  scheme: MyPkg\n"
            )
        }
    }
}
