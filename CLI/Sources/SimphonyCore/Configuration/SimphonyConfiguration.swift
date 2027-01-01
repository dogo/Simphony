import Foundation
import SimphonyModel
import Yams

public enum MissingRuntimePolicy: String, Sendable, Hashable, Codable, CaseIterable {
    case fail
    case skip
}

public enum RuntimeSelectionPolicy: String, Sendable, Hashable, Codable, CaseIterable {
    case latestPatch = "latest-patch"
}

public enum ReportFormat: String, Sendable, Hashable, Codable, CaseIterable {
    case console
    case json
    case junit
}

public enum CoverageFormat: String, Sendable, Hashable, Codable, CaseIterable {
    case json
    case cobertura
}

public struct CoverageConfiguration: Sendable, Hashable, Codable {
    public let enabled: Bool
    public let formats: [CoverageFormat]

    public init(
        enabled: Bool = false,
        formats: [CoverageFormat] = [.json, .cobertura]
    ) {
        self.enabled = enabled
        self.formats = formats
    }
}

public enum ConfigurationError: Error, Sendable, Equatable, CustomStringConvertible {
    case unsupportedConfigVersion(Int)
    case invalidYAML(String)
    case mutuallyExclusiveProjectAndWorkspace
    case missingProjectOrWorkspace
    case missingScheme
    case invalidParallelism(Int)
    case invalidRuntimeVersion(String)
    case invalidMissingRuntimePolicy(String)
    case invalidSelectionPolicy(String)
    case invalidReportFormat(String)
    case invalidCoverageFormat(String)
    case emptySelectionAfterFilters

    public var description: String {
        switch self {
        case let .unsupportedConfigVersion(version):
            "Unsupported simphony.yml version '\(version)'. Only version 1 is supported."
        case let .invalidYAML(details):
            "Failed to parse simphony.yml: \(details)"
        case .mutuallyExclusiveProjectAndWorkspace:
            "Options '--project', '--workspace', and '--package' are mutually exclusive."
        case .missingProjectOrWorkspace:
            "Either '--project', '--workspace', or '--package' must be specified (via CLI or simphony.yml), or run from a directory containing Package.swift."
        case .missingScheme:
            "A scheme must be specified via '--scheme' or simphony.yml."
        case let .invalidParallelism(value):
            "Parallelism must be at least 1 (got \(value))."
        case let .invalidRuntimeVersion(raw):
            "Invalid runtime version '\(raw)'. Expected integer components such as '18', '18.2', or '18.2.1'."
        case let .invalidMissingRuntimePolicy(raw):
            "Invalid missing-runtime policy '\(raw)'. Expected 'fail' or 'skip'."
        case let .invalidSelectionPolicy(raw):
            "Invalid runtime selection policy '\(raw)'. Only 'latest-patch' is supported in v0.1."
        case let .invalidReportFormat(raw):
            "Invalid report format '\(raw)'. Expected 'console', 'json', or 'junit'."
        case let .invalidCoverageFormat(raw):
            "Invalid coverage format '\(raw)'. Expected 'json' or 'cobertura'."
        case .emptySelectionAfterFilters:
            "No tests remain after applying runtime and test filters."
        }
    }
}

public struct CLIConfigurationOverrides: Sendable, Hashable {
    public var projectPath: String?
    public var workspacePath: String?
    public var packagePath: String?
    public var scheme: String?
    public var configuration: String?
    public var requestedDevice: String?
    public var runtimeFilters: [String]
    public var defaultRuntime: String?
    public var parallelism: Int?
    public var outputDirectory: String?
    public var reportFormats: [String]?
    public var coverageEnabled: Bool
    public var coverageFormats: [String]?
    public var onlyTesting: [String]
    public var skipTesting: [String]
    public var missingRuntime: String?
    public var reuseBuild: Bool?
    public var sourcePackagesPath: String?
    public var verbose: Bool
    public var dryRun: Bool

    public init(
        projectPath: String? = nil,
        workspacePath: String? = nil,
        packagePath: String? = nil,
        scheme: String? = nil,
        configuration: String? = nil,
        requestedDevice: String? = nil,
        runtimeFilters: [String] = [],
        defaultRuntime: String? = nil,
        parallelism: Int? = nil,
        outputDirectory: String? = nil,
        reportFormats: [String]? = nil,
        coverageEnabled: Bool = false,
        coverageFormats: [String]? = nil,
        onlyTesting: [String] = [],
        skipTesting: [String] = [],
        missingRuntime: String? = nil,
        reuseBuild: Bool? = nil,
        sourcePackagesPath: String? = nil,
        verbose: Bool = false,
        dryRun: Bool = false
    ) {
        self.projectPath = projectPath
        self.workspacePath = workspacePath
        self.packagePath = packagePath
        self.scheme = scheme
        self.configuration = configuration
        self.requestedDevice = requestedDevice
        self.runtimeFilters = runtimeFilters
        self.defaultRuntime = defaultRuntime
        self.parallelism = parallelism
        self.outputDirectory = outputDirectory
        self.reportFormats = reportFormats
        self.coverageEnabled = coverageEnabled
        self.coverageFormats = coverageFormats
        self.onlyTesting = onlyTesting
        self.skipTesting = skipTesting
        self.missingRuntime = missingRuntime
        self.reuseBuild = reuseBuild
        self.sourcePackagesPath = sourcePackagesPath
        self.verbose = verbose
        self.dryRun = dryRun
    }
}

public struct SimphonyConfiguration: Sendable, Hashable {
    public let container: ProjectContainer
    public let scheme: String
    public let buildConfiguration: String
    public let defaultRuntime: RuntimeVersion?
    public let runtimeFilters: [RuntimeVersion]
    public let missingRuntimePolicy: MissingRuntimePolicy
    public let selectionPolicy: RuntimeSelectionPolicy
    public let requestedDevice: String?
    public let preferredDevices: [String]
    public let parallelism: Int
    public let reuseBuild: Bool
    /// Where xcodebuild clones Swift packages; nil keeps them in the run's tmp directory.
    public let sourcePackagesPath: String?
    public let reportFormats: [ReportFormat]
    public let coverage: CoverageConfiguration
    public let outputDirectory: String
    public let outputDirectoryExplicitlyConfigured: Bool
    public let onlyTesting: [String]
    public let skipTesting: [String]
    public let verbose: Bool
    public let dryRun: Bool

    public init(
        container: ProjectContainer,
        scheme: String,
        buildConfiguration: String = "Debug",
        defaultRuntime: RuntimeVersion? = nil,
        runtimeFilters: [RuntimeVersion] = [],
        missingRuntimePolicy: MissingRuntimePolicy = .fail,
        selectionPolicy: RuntimeSelectionPolicy = .latestPatch,
        requestedDevice: String? = nil,
        preferredDevices: [String] = [],
        parallelism: Int = 1,
        reuseBuild: Bool = true,
        sourcePackagesPath: String? = nil,
        reportFormats: [ReportFormat] = [.console, .json, .junit],
        coverage: CoverageConfiguration = CoverageConfiguration(),
        outputDirectory: String = ".simphony/results",
        outputDirectoryExplicitlyConfigured: Bool = false,
        onlyTesting: [String] = [],
        skipTesting: [String] = [],
        verbose: Bool = false,
        dryRun: Bool = false
    ) {
        self.container = container
        self.scheme = scheme
        self.buildConfiguration = buildConfiguration
        self.defaultRuntime = defaultRuntime
        self.runtimeFilters = runtimeFilters
        self.missingRuntimePolicy = missingRuntimePolicy
        self.selectionPolicy = selectionPolicy
        self.requestedDevice = requestedDevice
        self.preferredDevices = preferredDevices
        self.parallelism = parallelism
        self.reuseBuild = reuseBuild
        self.sourcePackagesPath = sourcePackagesPath
        self.reportFormats = reportFormats
        self.coverage = coverage
        self.outputDirectory = outputDirectory
        self.outputDirectoryExplicitlyConfigured = outputDirectoryExplicitlyConfigured
        self.onlyTesting = onlyTesting
        self.skipTesting = skipTesting
        self.verbose = verbose
        self.dryRun = dryRun
    }
}

public struct ConfigurationLoader: Sendable {
    private let packageInspector: SwiftPackageInspector

    public init(packageInspector: SwiftPackageInspector = SwiftPackageInspector()) {
        self.packageInspector = packageInspector
    }

    private struct YAMLDocument: Decodable {
        struct ProjectSection: Decodable {
            let project: String?
            let workspace: String?
            let package: String?
            let scheme: String?
            let configuration: String?
        }

        struct RuntimeSection: Decodable {
            let `default`: String?
            let missing: String?
            let selection: String?
        }

        struct SimulatorSection: Decodable {
            let preferredDevices: [String]?
        }

        struct ExecutionSection: Decodable {
            let parallelism: Int?
            let reuseBuild: Bool?
            let sourcePackagesPath: String?
        }

        struct ReportSection: Decodable {
            let formats: [String]?
            let output: String?
        }

        struct CoverageSection: Decodable {
            let enabled: Bool
            let formats: [String]?

            private enum CodingKeys: String, CodingKey {
                case enabled
                case formats
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
                formats = try container.decodeIfPresent([String].self, forKey: .formats)
            }
        }

        let version: Int?
        let project: ProjectSection?
        let runtime: RuntimeSection?
        let simulator: SimulatorSection?
        let execution: ExecutionSection?
        let report: ReportSection?
        let coverage: CoverageSection?
    }

    public func load(
        yamlFilePath: String? = nil,
        workingDirectory: String = FileManager.default.currentDirectoryPath,
        overrides: CLIConfigurationOverrides = CLIConfigurationOverrides()
    ) throws -> SimphonyConfiguration {
        let resolvedYAMLPath: String?
        if let yamlFilePath {
            resolvedYAMLPath = yamlFilePath
        } else {
            let defaultYAML = URL(fileURLWithPath: workingDirectory)
                .appendingPathComponent("simphony.yml")
                .path
            resolvedYAMLPath = FileManager.default.fileExists(atPath: defaultYAML) ? defaultYAML : nil
        }

        let yamlString: String? = if let resolvedYAMLPath {
            try String(contentsOfFile: resolvedYAMLPath, encoding: .utf8)
        } else {
            nil
        }

        let detectedPackagePath = SwiftPackageInspector.autoDetectPackageDirectory(in: workingDirectory)

        return try resolve(
            yamlString: yamlString,
            overrides: overrides,
            workingDirectory: workingDirectory,
            detectedPackagePath: detectedPackagePath
        )
    }

    public func resolve(
        yamlString: String?,
        overrides: CLIConfigurationOverrides = CLIConfigurationOverrides(),
        workingDirectory: String = FileManager.default.currentDirectoryPath,
        detectedPackagePath: String? = nil
    ) throws -> SimphonyConfiguration {
        let yamlDoc: YAMLDocument?
        if let yamlString {
            do {
                let decoded = try YAMLDecoder().decode(YAMLDocument.self, from: yamlString)
                if let version = decoded.version, version != 1 {
                    throw ConfigurationError.unsupportedConfigVersion(version)
                }
                yamlDoc = decoded
            } catch let error as ConfigurationError {
                throw error
            } catch {
                throw ConfigurationError.invalidYAML(error.localizedDescription)
            }
        } else {
            yamlDoc = nil
        }

        // Validate mutual exclusivity at CLI level and YAML level independently.
        let cliContainerCount = [overrides.projectPath, overrides.workspacePath, overrides.packagePath]
            .compactMap(\.self)
            .count
        if cliContainerCount > 1 {
            throw ConfigurationError.mutuallyExclusiveProjectAndWorkspace
        }

        let yamlContainerCount = [yamlDoc?.project?.project, yamlDoc?.project?.workspace, yamlDoc?.project?.package]
            .compactMap(\.self)
            .count
        if yamlContainerCount > 1 {
            throw ConfigurationError.mutuallyExclusiveProjectAndWorkspace
        }

        let container: ProjectContainer
        if let cliProject = overrides.projectPath {
            container = .project(cliProject)
        } else if let cliWorkspace = overrides.workspacePath {
            container = .workspace(cliWorkspace)
        } else if let cliPackage = overrides.packagePath {
            container = .package(SwiftPackageInspector.normalizePackageDirectory(cliPackage))
        } else if let yamlWorkspace = yamlDoc?.project?.workspace {
            container = .workspace(yamlWorkspace)
        } else if let yamlProject = yamlDoc?.project?.project {
            container = .project(yamlProject)
        } else if let yamlPackage = yamlDoc?.project?.package {
            container = .package(SwiftPackageInspector.normalizePackageDirectory(yamlPackage))
        } else if let detectedPackagePath {
            container = .package(SwiftPackageInspector.normalizePackageDirectory(detectedPackagePath))
        } else {
            throw ConfigurationError.missingProjectOrWorkspace
        }

        // A YAML scheme written for a project or workspace does not apply to a package passed via '--package'.
        let yamlSchemeBelongsToXcodeContainer = yamlDoc?.project?.project != nil || yamlDoc?.project?.workspace != nil
        let yamlScheme = overrides.packagePath != nil && yamlSchemeBelongsToXcodeContainer
            ? nil
            : yamlDoc?.project?.scheme
        let explicitScheme = overrides.scheme ?? yamlScheme
        let scheme: String
        if let explicitScheme {
            guard !explicitScheme.isEmpty else {
                throw ConfigurationError.missingScheme
            }
            scheme = explicitScheme
        } else if case let .package(packagePath) = container {
            let inspectionPath: String = if packagePath.hasPrefix("/") {
                packagePath
            } else {
                URL(fileURLWithPath: workingDirectory, isDirectory: true)
                    .appendingPathComponent(packagePath)
                    .standardizedFileURL
                    .path
            }
            let packageDescription = try packageInspector.inspect(packagePath: inspectionPath)
            scheme = packageDescription.defaultTestableSchemeName
        } else {
            throw ConfigurationError.missingScheme
        }

        let buildConfiguration = overrides.configuration ?? yamlDoc?.project?.configuration ?? "Debug"

        let rawDefaultRuntime = overrides.defaultRuntime ?? yamlDoc?.runtime?.default
        let defaultRuntime = try rawDefaultRuntime.map(RuntimeVersionParser.parse)

        let runtimeFilters = try overrides.runtimeFilters.map(RuntimeVersionParser.parse)

        let rawMissing = overrides.missingRuntime ?? yamlDoc?.runtime?.missing ?? MissingRuntimePolicy.fail.rawValue
        guard let missingPolicy = MissingRuntimePolicy(rawValue: rawMissing.lowercased()) else {
            throw ConfigurationError.invalidMissingRuntimePolicy(rawMissing)
        }

        let rawSelection = yamlDoc?.runtime?.selection ?? RuntimeSelectionPolicy.latestPatch.rawValue
        guard let selectionPolicy = RuntimeSelectionPolicy(rawValue: rawSelection.lowercased()) else {
            throw ConfigurationError.invalidSelectionPolicy(rawSelection)
        }

        let parallelism = overrides.parallelism ?? yamlDoc?.execution?.parallelism ?? 1
        guard parallelism >= 1 else {
            throw ConfigurationError.invalidParallelism(parallelism)
        }

        let reuseBuild = overrides.reuseBuild ?? yamlDoc?.execution?.reuseBuild ?? true

        let rawFormats = overrides.reportFormats ?? yamlDoc?.report?.formats ?? ["console", "json", "junit"]
        var formats: [ReportFormat] = []
        for raw in rawFormats {
            guard let format = ReportFormat(rawValue: raw.lowercased()) else {
                throw ConfigurationError.invalidReportFormat(raw)
            }
            if !formats.contains(format) {
                formats.append(format)
            }
        }

        let coverageEnabled = overrides.coverageEnabled || (yamlDoc?.coverage?.enabled ?? false)
        let rawCoverageFormats = overrides.coverageFormats ?? yamlDoc?.coverage?.formats ?? ["json", "cobertura"]
        var coverageFormats: [CoverageFormat] = []
        for raw in rawCoverageFormats {
            guard let format = CoverageFormat(rawValue: raw.lowercased()) else {
                throw ConfigurationError.invalidCoverageFormat(raw)
            }
            if !coverageFormats.contains(format) {
                coverageFormats.append(format)
            }
        }
        let coverage = CoverageConfiguration(enabled: coverageEnabled, formats: coverageFormats)

        let outputDirectory = overrides.outputDirectory ?? yamlDoc?.report?.output ?? ".simphony/results"
        let outputDirectoryExplicitlyConfigured = overrides.outputDirectory != nil || yamlDoc?.report?.output != nil

        return SimphonyConfiguration(
            container: container,
            scheme: scheme,
            buildConfiguration: buildConfiguration,
            defaultRuntime: defaultRuntime,
            runtimeFilters: runtimeFilters,
            missingRuntimePolicy: missingPolicy,
            selectionPolicy: selectionPolicy,
            requestedDevice: overrides.requestedDevice,
            preferredDevices: yamlDoc?.simulator?.preferredDevices ?? [],
            parallelism: parallelism,
            reuseBuild: reuseBuild,
            sourcePackagesPath: overrides.sourcePackagesPath ?? yamlDoc?.execution?.sourcePackagesPath,
            reportFormats: formats,
            coverage: coverage,
            outputDirectory: outputDirectory,
            outputDirectoryExplicitlyConfigured: outputDirectoryExplicitlyConfigured,
            onlyTesting: overrides.onlyTesting,
            skipTesting: overrides.skipTesting,
            verbose: overrides.verbose,
            dryRun: overrides.dryRun
        )
    }
}
