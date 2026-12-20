import Darwin
import Foundation
import SimphonyModel

public struct ExecutionOutcome: Sendable, Hashable {
    public let plan: ExecutionPlan
    public let report: SimphonyReport
    public let exitCode: SimphonyExitCode
    public let outputDirectory: String

    public init(
        plan: ExecutionPlan,
        report: SimphonyReport,
        exitCode: SimphonyExitCode,
        outputDirectory: String
    ) {
        self.plan = plan
        self.report = report
        self.exitCode = exitCode
        self.outputDirectory = outputDirectory
    }
}

public struct XcodebuildExecutor: Sendable {
    private let processRunner: any ProcessRunning
    private let discoveryService: DiscoveryService
    private let catalogProvider: any SimulatorCatalogProviding
    private let destinationProvider: any SchemeDestinationProviding
    private let planner: ExecutionPlanner
    private let inventoryParser: XcodeInventoryParser
    private let xcresultParser: XCResultParser
    private let xcresultMerger: XCResultMerger
    private let coverageCollector: CoverageCollector
    private let xcodebuildPath: String
    private let verboseLogger: (@Sendable (String) -> Void)?

    public init(
        processRunner: any ProcessRunning = SystemProcessRunner(),
        discoveryService: DiscoveryService = DiscoveryService(),
        catalogProvider: (any SimulatorCatalogProviding)? = nil,
        destinationProvider: (any SchemeDestinationProviding)? = nil,
        planner: ExecutionPlanner = ExecutionPlanner(),
        inventoryParser: XcodeInventoryParser = XcodeInventoryParser(),
        xcresultParser: XCResultParser? = nil,
        xcresultMerger: XCResultMerger? = nil,
        coverageCollector: CoverageCollector? = nil,
        xcodebuildPath: String = "/usr/bin/xcodebuild",
        verboseLogger: (@Sendable (String) -> Void)? = nil
    ) {
        self.processRunner = processRunner
        self.discoveryService = discoveryService
        self.catalogProvider = catalogProvider ?? SimctlClient(processRunner: processRunner)
        self.destinationProvider = destinationProvider
            ?? SchemeDestinationResolver(processRunner: processRunner, xcodebuildPath: xcodebuildPath)
        self.planner = planner
        self.inventoryParser = inventoryParser
        self.xcresultParser = xcresultParser ?? XCResultParser(processRunner: processRunner)
        let resolvedMerger = xcresultMerger ?? XCResultMerger(processRunner: processRunner)
        self.xcresultMerger = resolvedMerger
        self.coverageCollector = coverageCollector
            ?? CoverageCollector(processRunner: processRunner, merger: resolvedMerger)
        self.xcodebuildPath = xcodebuildPath
        self.verboseLogger = verboseLogger
    }

    private func logVerbose(_ configuration: SimphonyConfiguration, _ message: String) {
        guard configuration.verbose else { return }
        verboseLogger?("[simphony] \(message)")
    }

    public func execute(configuration: SimphonyConfiguration) async throws -> ExecutionOutcome {
        let startTime = Date()
        let fileManager = FileManager.default
        let outputDir = URL(fileURLWithPath: configuration.outputDirectory).standardizedFileURL
        try fileManager.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let outputLock = try OutputDirectoryLock.acquire(in: outputDir)
        defer { outputLock.release() }

        let runID = String(UUID().uuidString.prefix(8)).lowercased()
        let logsDir = outputDir.appendingPathComponent("logs", isDirectory: true)
        let xcresultsDir = outputDir.appendingPathComponent("xcresults", isDirectory: true)
        let coverageDir = outputDir.appendingPathComponent("coverage", isDirectory: true)
        let tmpDir = outputDir.appendingPathComponent("tmp/run-\(runID)", isDirectory: true)

        // Fail-closed cleanup of stale xcresults and coverage outputs from prior runs.
        do {
            try removeItemIfPresent(at: xcresultsDir)
            try removeItemIfPresent(at: coverageDir)
        } catch {
            let emptyPlan = ExecutionPlan(
                validationMode: .provisional,
                scheme: configuration.scheme,
                buildConfiguration: configuration.buildConfiguration,
                defaultRuntimeDescription: configuration.defaultRuntime?.description,
                missingRuntimePolicy: configuration.missingRuntimePolicy,
                groups: [],
                entries: [],
                missingRequirements: [],
                diagnostics: []
            )
            return finalizeEarly(
                plan: emptyPlan,
                configuration: configuration,
                outputDir: outputDir,
                exitCode: .reportingFailure,
                errors: ["Failed to clean previous output artifacts: \(error.localizedDescription)"],
                startTime: startTime
            )
        }

        try fileManager.createDirectory(at: logsDir, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: xcresultsDir, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        logVerbose(configuration, "Loading simulator catalog and scheme destinations for '\(configuration.scheme)'...")
        let catalog = try await catalogProvider.loadCatalog()
        var destinationWarnings: [String] = []
        let eligibleUDIDs: Set<String>?
        do {
            if let eligibility = try await destinationProvider.eligibleDestinations(
                container: configuration.container,
                scheme: configuration.scheme,
                configuration: configuration.buildConfiguration
            ) {
                eligibleUDIDs = eligibility.compatibleSimulatorUDIDs
                logVerbose(configuration, "Scheme '\(configuration.scheme)' eligible simulator UDIDs: \(eligibility.compatibleSimulatorUDIDs.count)")
            } else {
                eligibleUDIDs = nil
                if destinationProvider is SchemeDestinationResolver {
                    destinationWarnings.append(
                        "Scheme destination eligibility could not be determined via 'xcodebuild -showdestinations'; falling back to simctl catalog."
                    )
                }
            }
        } catch {
            eligibleUDIDs = nil
            destinationWarnings.append(
                "Failed to query 'xcodebuild -showdestinations' (\(error.localizedDescription)); falling back to simctl catalog."
            )
        }

        let provisionalDiscovery = try discoveryService.discoverProvisional(
            container: configuration.container,
            scheme: configuration.scheme
        )

        let provisionalPlan: ExecutionPlan?
        do {
            provisionalPlan = try planner.plan(
                discovery: provisionalDiscovery,
                catalog: catalog,
                configuration: configuration,
                eligibleDeviceUDIDs: eligibleUDIDs
            )
        } catch ConfigurationError.emptySelectionAfterFilters {
            provisionalPlan = nil
        }

        let fallbackProvisionalPlan = provisionalPlan ?? ExecutionPlan(
            validationMode: provisionalDiscovery.validationMode,
            scheme: configuration.scheme,
            buildConfiguration: configuration.buildConfiguration,
            defaultRuntimeDescription: configuration.defaultRuntime?.description,
            missingRuntimePolicy: configuration.missingRuntimePolicy,
            groups: [],
            entries: [],
            missingRequirements: [],
            diagnostics: provisionalDiscovery.diagnostics
        )

        // Choose a simulator destination to build and enumerate authoritative tests before enforcing
        // discovery/missing-runtime gates (tests may be excluded by #if or Xcode test plans).
        let buildDestinationUDID: String? = provisionalPlan?.groups.last?.deviceUDID
            ?? SimulatorSelector().selectLatestAvailable(
                in: catalog,
                requestedDevice: configuration.requestedDevice,
                preferredDevices: configuration.preferredDevices,
                eligibleDeviceUDIDs: eligibleUDIDs
            )?.device.udid

        guard let buildDestinationUDID else {
            let errors = fallbackProvisionalPlan.missingRequirements.isEmpty
                ? ["No compatible iOS Simulator is available for scheme '\(configuration.scheme)'."]
                : fallbackProvisionalPlan.missingRequirements.map {
                    "Missing required runtime '\($0.requestedConstraint)' for \($0.testIdentifiers.count) test(s)."
                }
            return finalizeEarly(
                plan: fallbackProvisionalPlan,
                configuration: configuration,
                outputDir: outputDir,
                exitCode: .runtimeUnavailable,
                errors: errors,
                startTime: startTime
            )
        }

        // Step 1: build-for-testing into shared DerivedData with a stable SourcePackages checkout root
        let sharedDerivedData = tmpDir.appendingPathComponent("DerivedData", isDirectory: true)
        let sharedSourcePackagesDir = configuration.sourcePackagesPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? tmpDir.appendingPathComponent("SourcePackages", isDirectory: true)
        let buildLogURL = logsDir.appendingPathComponent("build.log")
        let buildArgs = XcodebuildCommandBuilder.buildForTestingArguments(
            container: configuration.container,
            scheme: configuration.scheme,
            configuration: configuration.buildConfiguration,
            derivedDataPath: sharedDerivedData.path,
            destinationUDID: buildDestinationUDID,
            enableCodeCoverage: configuration.coverage.enabled,
            clonedSourcePackagesDirPath: sharedSourcePackagesDir.path
        )

        logVerbose(configuration, "Running xcodebuild build-for-testing on destination \(buildDestinationUDID)...")
        let buildOutput: ProcessOutput
        do {
            buildOutput = try await processRunner.run(executable: xcodebuildPath, arguments: buildArgs)
        } catch is CancellationError {
            return finalizeEarly(
                plan: fallbackProvisionalPlan,
                configuration: configuration,
                outputDir: outputDir,
                exitCode: .interrupted,
                errors: ["Execution interrupted during build-for-testing."],
                startTime: startTime
            )
        }
        try? writeCombinedLog(buildOutput, to: buildLogURL)

        guard buildOutput.exitCode == 0 else {
            return finalizeEarly(
                plan: fallbackProvisionalPlan,
                configuration: configuration,
                outputDir: outputDir,
                exitCode: .buildFailure,
                errors: ["xcodebuild build-for-testing failed with exit code \(buildOutput.exitCode). See \(buildLogURL.path)."],
                startTime: startTime
            )
        }

        // Step 2: authoritative test enumeration via xcodebuild -enumerate-tests
        let enumerationPath = tmpDir.appendingPathComponent("enumeration.json").path
        try? fileManager.removeItem(atPath: enumerationPath)

        let enumArgs = XcodebuildCommandBuilder.enumerateTestsArguments(
            container: configuration.container,
            scheme: configuration.scheme,
            configuration: configuration.buildConfiguration,
            derivedDataPath: sharedDerivedData.path,
            destinationUDID: buildDestinationUDID,
            outputPath: enumerationPath,
            clonedSourcePackagesDirPath: sharedSourcePackagesDir.path
        )
        logVerbose(configuration, "Enumerating authoritative tests via xcodebuild -enumerate-tests...")
        let enumOutput: ProcessOutput
        do {
            enumOutput = try await processRunner.run(executable: xcodebuildPath, arguments: enumArgs)
        } catch is CancellationError {
            return finalizeEarly(
                plan: fallbackProvisionalPlan,
                configuration: configuration,
                outputDir: outputDir,
                exitCode: .interrupted,
                errors: ["Execution interrupted during test enumeration."],
                startTime: startTime
            )
        }
        let enumLogURL = logsDir.appendingPathComponent("enumerate.log")
        try? writeCombinedLog(enumOutput, to: enumLogURL)

        guard enumOutput.exitCode == 0, fileManager.fileExists(atPath: enumerationPath) else {
            return finalizeEarly(
                plan: fallbackProvisionalPlan,
                configuration: configuration,
                outputDir: outputDir,
                exitCode: .discoveryFailure,
                errors: ["xcodebuild -enumerate-tests failed (exit \(enumOutput.exitCode)). See \(enumLogURL.path)."],
                startTime: startTime
            )
        }

        let inventory: XcodeTestInventory
        do {
            inventory = try inventoryParser.parse(filePath: enumerationPath)
        } catch {
            return finalizeEarly(
                plan: fallbackProvisionalPlan,
                configuration: configuration,
                outputDir: outputDir,
                exitCode: .discoveryFailure,
                errors: [String(describing: error)],
                startTime: startTime
            )
        }

        // Step 3: validated discovery & validated execution plan
        let validatedDiscovery = try discoveryService.discoverValidated(
            container: configuration.container,
            scheme: configuration.scheme,
            inventory: inventory
        )
        let validatedPlan = try planner.plan(
            discovery: validatedDiscovery,
            catalog: catalog,
            configuration: configuration,
            eligibleDeviceUDIDs: eligibleUDIDs
        )
        logVerbose(
            configuration,
            "Validated plan: \(validatedPlan.groups.count) runtime group(s), \(validatedPlan.entries.count) test entry/entries."
        )

        if validatedPlan.hasDiscoveryErrors {
            let errors = validatedPlan.diagnostics
                .filter { $0.severity == .error }
                .map(\.description)
            return finalizeEarly(
                plan: validatedPlan,
                configuration: configuration,
                outputDir: outputDir,
                exitCode: .discoveryFailure,
                errors: errors,
                startTime: startTime
            )
        }

        if validatedPlan.hasMissingRuntimes, configuration.missingRuntimePolicy == .fail {
            let errors = validatedPlan.missingRequirements.map {
                "Missing required runtime '\($0.requestedConstraint)' for \($0.testIdentifiers.count) test(s)."
            }
            return finalizeEarly(
                plan: validatedPlan,
                configuration: configuration,
                outputDir: outputDir,
                exitCode: .runtimeUnavailable,
                errors: errors,
                startTime: startTime
            )
        }

        if validatedPlan.groups.isEmpty {
            return finalizeEarly(
                plan: validatedPlan,
                configuration: configuration,
                outputDir: outputDir,
                exitCode: validatedPlan.plannedExitCode,
                errors: [],
                startTime: startTime
            )
        }

        var planWriteError: String?
        do {
            try writeDataAtomically(
                validatedPlan.encodePrettyJSON(),
                to: outputDir.appendingPathComponent("plan.json")
            )
        } catch {
            planWriteError = "Failed to write plan.json: \(error.localizedDescription)"
        }

        // Step 4: execute each runtime group with bounded parallelism
        let entriesByID = Dictionary(uniqueKeysWithValues: validatedPlan.entries.map { ($0.identifier, $0) })
        let maxConcurrency = max(1, configuration.parallelism)

        let groupResults = await runGroupsWithBoundedParallelism(
            groups: validatedPlan.groups,
            maxConcurrency: maxConcurrency
        ) { group in
            await executeGroup(
                group: group,
                configuration: configuration,
                primaryBuildDestinationUDID: buildDestinationUDID,
                sharedDerivedData: sharedDerivedData,
                sharedSourcePackagesDir: sharedSourcePackagesDir,
                logsDir: logsDir,
                xcresultsDir: xcresultsDir,
                tmpDir: tmpDir,
                entriesByID: entriesByID,
                isolateDerivedData: configuration.parallelism > 1 || !configuration.reuseBuild
            )
        }

        let orderedResults = groupResults.sorted { lhs, rhs in
            if lhs.summary.runtimeVersion != rhs.summary.runtimeVersion {
                return lhs.summary.runtimeVersion < rhs.summary.runtimeVersion
            }
            return lhs.summary.destination.deviceUDID < rhs.summary.destination.deviceUDID
        }

        var observedExitCodes: [SimphonyExitCode] = []
        var allRecords: [TestExecutionRecord] = []
        var allRuntimeSummaries: [RuntimeSummary] = []
        var allWarnings: [String] = destinationWarnings + validatedPlan.diagnostics
            .filter { $0.severity == .warning }
            .map(\.description)
        var allErrors: [String] = []

        if let planWriteError {
            allErrors.append(planWriteError)
            observedExitCodes.append(.reportingFailure)
        }

        if Task.isCancelled {
            observedExitCodes.append(.interrupted)
            allErrors.append("Execution was cancelled before all simulator groups completed.")
        }

        for result in orderedResults {
            allRuntimeSummaries.append(result.summary)
            allRecords.append(contentsOf: result.records)
            allWarnings.append(contentsOf: result.warnings)
            allErrors.append(contentsOf: result.errors)
            observedExitCodes.append(contentsOf: result.exitCodes)
        }

        // Record missing-runtime entries when running under `skip` policy.
        if validatedPlan.hasMissingRuntimes {
            observedExitCodes.append(.incompleteCoverage)
            for entry in validatedPlan.entries where !entry.missingConstraints.isEmpty {
                for missing in entry.missingConstraints {
                    allRecords.append(
                        TestExecutionRecord(
                            identifier: entry.identifier,
                            target: entry.targetName,
                            suite: entry.suitePath.joined(separator: "/"),
                            requestedConstraints: entry.requestedConstraints,
                            effectiveRuntime: nil,
                            missingConstraint: missing,
                            destination: nil,
                            status: .missingRuntime,
                            durationSeconds: 0,
                            diagnostics: ["Runtime '\(missing)' is not installed or has no compatible simulator."]
                        )
                    )
                }
            }
        }

        // Step 5: consolidate .xcresult bundles into xcresults/combined.xcresult
        let producedXCResults = orderedResults.compactMap(\.summary.xcresultPath)
        var combinedXCResultPath: String?
        if !producedXCResults.isEmpty {
            if Task.isCancelled {
                observedExitCodes.append(.interrupted)
            } else {
                let combinedURL = xcresultsDir.appendingPathComponent("combined.xcresult")
                logVerbose(configuration, "Merging \(producedXCResults.count) xcresult bundle(s) into \(combinedURL.path)...")
                do {
                    combinedXCResultPath = try await xcresultMerger.merge(
                        xcresultPaths: producedXCResults,
                        outputPath: combinedURL.path
                    )
                } catch is CancellationError {
                    observedExitCodes.append(.interrupted)
                    allErrors.append("Execution interrupted during xcresult merge.")
                } catch {
                    allErrors.append("Failed to merge xcresult bundles: \(error)")
                    observedExitCodes.append(.reportingFailure)
                }
            }
        }

        // Step 6: collect, merge, and publish code coverage BEFORE publishing report.json
        var coverageSummary: CoverageSummary?
        if configuration.coverage.enabled {
            if Task.isCancelled {
                observedExitCodes.append(.interrupted)
            } else {
                let coverageRuntimesDir = coverageDir.appendingPathComponent("runtimes", isDirectory: true)
                let executedGroupIDs = Set(orderedResults.map { "\($0.summary.runtimeVersion)|\($0.summary.destination.deviceUDID)" })
                var coverageInputs: [RuntimeCoverageInput] = orderedResults.map { result in
                    RuntimeCoverageInput(
                        runtimeVersion: result.summary.runtimeVersion,
                        runtimeName: result.summary.runtimeName,
                        slug: XcodebuildCommandBuilder.runtimeSlug(for: result.summary.runtimeVersion),
                        xcresultPath: result.summary.xcresultPath,
                        executionIncomplete: result.executionIncomplete,
                        incompletenessReason: result.incompletenessReason,
                        derivedDataPath: result.derivedDataPath,
                        usedIndependentRebuild: result.usedIndependentRebuild
                    )
                }
                for group in validatedPlan.groups {
                    let key = "\(group.runtimeVersion)|\(group.deviceUDID)"
                    if !executedGroupIDs.contains(key) {
                        coverageInputs.append(
                            RuntimeCoverageInput(
                                runtimeVersion: group.runtimeVersion,
                                runtimeName: group.runtimeName,
                                slug: XcodebuildCommandBuilder.runtimeSlug(for: group.runtimeVersion),
                                xcresultPath: nil,
                                executionIncomplete: true,
                                incompletenessReason: "runtime did not execute"
                            )
                        )
                    }
                }
                let missingLabels = validatedPlan.missingRequirements.map(\.requestedConstraint)

                logVerbose(configuration, "Collecting and merging code coverage across \(coverageInputs.count) runtime(s)...")
                do {
                    let collected = try await coverageCollector.collect(
                        inputs: coverageInputs,
                        missingRuntimeLabels: missingLabels,
                        primaryDerivedDataPath: sharedDerivedData.path,
                        coverageRuntimesDirectory: coverageRuntimesDir
                    )
                    allWarnings.append(contentsOf: collected.warnings)
                    if collected.hasCollectionErrors {
                        allErrors.append(contentsOf: collected.errors)
                        observedExitCodes.append(.reportingFailure)
                    }

                    var publishedPaths = PublishedCoveragePaths.empty
                    if collected.hasValidCoverage {
                        do {
                            publishedPaths = try publishCoverageArtifacts(
                                coverageResult: collected,
                                configuration: configuration,
                                outputDir: outputDir
                            )
                        } catch {
                            try? fileManager.removeItem(at: coverageDir)
                            allErrors.append("Failed to publish code coverage artifacts: \(error.localizedDescription)")
                            observedExitCodes.append(.reportingFailure)
                        }
                    }

                    coverageSummary = collected.combined.makeSummary(
                        combinedJSONPath: publishedPaths.combinedJSONPath,
                        coberturaXMLPath: publishedPaths.coberturaXMLPath,
                        runtimeReportPaths: publishedPaths.runtimeReportPaths
                    )
                } catch is CancellationError {
                    observedExitCodes.append(.interrupted)
                    allErrors.append("Execution interrupted during code coverage collection.")
                } catch {
                    allErrors.append("Failed to collect code coverage: \(error)")
                    observedExitCodes.append(.reportingFailure)
                }
            }
        }

        if Task.isCancelled {
            observedExitCodes.append(.interrupted)
        }

        var finalExitCode = SimphonyExitCode.resolve(observedExitCodes)
        let totalDuration = Date().timeIntervalSince(startTime)

        var report = SimphonyReport(
            validationMode: validatedPlan.validationMode,
            scheme: configuration.scheme,
            buildConfiguration: configuration.buildConfiguration,
            exitCode: finalExitCode,
            totalDurationSeconds: totalDuration,
            runtimes: allRuntimeSummaries,
            tests: allRecords.sorted { lhs, rhs in
                let lhsRuntime = lhs.effectiveRuntime?.description ?? lhs.missingConstraint ?? ""
                let rhsRuntime = rhs.effectiveRuntime?.description ?? rhs.missingConstraint ?? ""
                if lhsRuntime != rhsRuntime {
                    return lhsRuntime < rhsRuntime
                }
                return lhs.identifier < rhs.identifier
            },
            missingRequirements: validatedPlan.missingRequirements,
            combinedXCResultPath: combinedXCResultPath,
            coverage: coverageSummary,
            warnings: allWarnings,
            errors: allErrors
        )

        do {
            try writeReportsTransactionally(
                report: report,
                configuration: configuration,
                outputDir: outputDir
            )
        } catch {
            allErrors.append("Failed to write reports: \(error.localizedDescription)")
            observedExitCodes.append(.reportingFailure)
            finalExitCode = SimphonyExitCode.resolve(observedExitCodes)
            report = SimphonyReport(
                validationMode: validatedPlan.validationMode,
                scheme: configuration.scheme,
                buildConfiguration: configuration.buildConfiguration,
                exitCode: finalExitCode,
                totalDurationSeconds: totalDuration,
                runtimes: allRuntimeSummaries,
                tests: report.tests,
                missingRequirements: validatedPlan.missingRequirements,
                combinedXCResultPath: combinedXCResultPath,
                coverage: coverageSummary,
                warnings: allWarnings,
                errors: allErrors
            )
            // Best-effort consistent report.json publication so JSON never contradicts finalExitCode.
            if configuration.reportFormats.contains(.json), let jsonData = try? report.encodePrettyJSON() {
                try? writeDataAtomically(jsonData, to: outputDir.appendingPathComponent("report.json"))
            }
        }

        return ExecutionOutcome(
            plan: validatedPlan,
            report: report,
            exitCode: finalExitCode,
            outputDirectory: outputDir.path
        )
    }

    // MARK: - Group Execution

    private struct GroupRunOutcome: Sendable {
        let summary: RuntimeSummary
        let records: [TestExecutionRecord]
        let warnings: [String]
        let errors: [String]
        let exitCodes: [SimphonyExitCode]
        let derivedDataPath: String
        let usedIndependentRebuild: Bool
        let executionIncomplete: Bool
        let incompletenessReason: String?
    }

    private func executeGroup(
        group: ExecutionGroup,
        configuration: SimphonyConfiguration,
        primaryBuildDestinationUDID: String,
        sharedDerivedData: URL,
        sharedSourcePackagesDir: URL,
        logsDir: URL,
        xcresultsDir: URL,
        tmpDir: URL,
        entriesByID: [String: PlannedTestEntry],
        isolateDerivedData: Bool
    ) async -> GroupRunOutcome {
        let groupStart = Date()
        let slug = XcodebuildCommandBuilder.runtimeSlug(for: group.runtimeVersion)
        let logURL = logsDir.appendingPathComponent("\(slug).log")
        let xcresultURL = xcresultsDir.appendingPathComponent("\(slug).xcresult")
        let responseFileURL = tmpDir.appendingPathComponent("only-\(slug).txt")
        let destination = ReportedDestination(deviceName: group.deviceName, deviceUDID: group.deviceUDID)
        let fileManager = FileManager.default

        var warnings: [String] = []
        var errors: [String] = []
        var exitCodes: [SimphonyExitCode] = []
        var effectiveDerivedDataPath = sharedDerivedData.path
        var usedIndependentRebuild = false

        do {
            try Task.checkCancellation()

            let responseContent = group.testIdentifiers.joined(separator: "\n") + "\n"
            try responseContent.write(to: responseFileURL, atomically: true, encoding: .utf8)
            try removeItemIfPresent(at: xcresultURL)

            let groupDerivedData: URL
            if !configuration.reuseBuild, group.deviceUDID != primaryBuildDestinationUDID {
                groupDerivedData = tmpDir.appendingPathComponent("DerivedData-\(slug)", isDirectory: true)
                effectiveDerivedDataPath = groupDerivedData.path
                usedIndependentRebuild = true
                let groupBuildLogURL = logsDir.appendingPathComponent("build-\(slug).log")
                let groupBuildArgs = XcodebuildCommandBuilder.buildForTestingArguments(
                    container: configuration.container,
                    scheme: configuration.scheme,
                    configuration: configuration.buildConfiguration,
                    derivedDataPath: groupDerivedData.path,
                    destinationUDID: group.deviceUDID,
                    enableCodeCoverage: configuration.coverage.enabled,
                    clonedSourcePackagesDirPath: sharedSourcePackagesDir.path
                )
                logVerbose(configuration, "Rebuilding for \(group.runtimeName) (\(group.deviceUDID))...")
                let groupBuildOut = try await processRunner.run(executable: xcodebuildPath, arguments: groupBuildArgs)
                try writeCombinedLog(groupBuildOut, to: groupBuildLogURL)
                if groupBuildOut.exitCode != 0 {
                    errors.append("Build failed for \(group.runtimeName) (exit \(groupBuildOut.exitCode)). See \(groupBuildLogURL.path).")
                    exitCodes.append(.buildFailure)
                    return makeFailedGroupOutcome(
                        group: group,
                        destination: destination,
                        entriesByID: entriesByID,
                        logPath: logURL.path,
                        xcresultPath: nil,
                        duration: Date().timeIntervalSince(groupStart),
                        warnings: warnings,
                        errors: errors,
                        exitCodes: exitCodes
                    )
                }

                // Re-enumerate the rebuilt artifact to verify the scheduled test IDs still exist (#07).
                let reEnumOutcome = try await verifyRebuiltInventory(
                    group: group,
                    configuration: configuration,
                    derivedData: groupDerivedData,
                    sharedSourcePackagesDir: sharedSourcePackagesDir,
                    slug: slug,
                    logsDir: logsDir,
                    tmpDir: tmpDir
                )
                warnings.append(contentsOf: reEnumOutcome.warnings)
                if !reEnumOutcome.errors.isEmpty {
                    errors.append(contentsOf: reEnumOutcome.errors)
                    exitCodes.append(.discoveryFailure)
                    return makeFailedGroupOutcome(
                        group: group,
                        destination: destination,
                        entriesByID: entriesByID,
                        logPath: logURL.path,
                        xcresultPath: nil,
                        duration: Date().timeIntervalSince(groupStart),
                        warnings: warnings,
                        errors: errors,
                        exitCodes: exitCodes
                    )
                }
            } else if isolateDerivedData {
                groupDerivedData = try prepareIsolatedDerivedData(
                    from: sharedDerivedData,
                    slug: slug,
                    tmpDir: tmpDir
                )
            } else {
                groupDerivedData = sharedDerivedData
            }

            let testArgs = XcodebuildCommandBuilder.testWithoutBuildingArguments(
                container: configuration.container,
                scheme: configuration.scheme,
                configuration: configuration.buildConfiguration,
                derivedDataPath: groupDerivedData.path,
                destinationUDID: group.deviceUDID,
                onlyTestingResponseFile: responseFileURL.path,
                resultBundlePath: xcresultURL.path,
                enableCodeCoverage: configuration.coverage.enabled,
                clonedSourcePackagesDirPath: sharedSourcePackagesDir.path
            )

            logVerbose(configuration, "Running \(group.testIdentifiers.count) test(s) on \(group.runtimeName) (\(group.deviceName))...")
            var testOutput = try await processRunner.run(executable: xcodebuildPath, arguments: testArgs)
            try writeCombinedLog(testOutput, to: logURL)

            var preParsedCases: [XCResultTestCase]?
            var shouldTriggerFallback = false
            if testOutput.exitCode != 0, configuration.reuseBuild {
                if !fileManager.fileExists(atPath: xcresultURL.path) {
                    shouldTriggerFallback = true
                } else {
                    do {
                        let parsed = try await xcresultParser.parse(xcresultPath: xcresultURL.path)
                        if parsed.isEmpty {
                            // Bundle exists but contains zero executed test cases -> launch/artifact failure.
                            shouldTriggerFallback = true
                        } else {
                            // Real test assertion results exist -> keep original results, never trigger fallback rebuild.
                            preParsedCases = parsed
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // Fall through to standard xcresult parsing error handling below.
                    }
                }
            }

            // Fallback: retry with an isolated destination rebuild when build reuse failed before executing tests.
            if shouldTriggerFallback {
                logVerbose(configuration, "Build reuse failed to execute tests on \(group.runtimeName); retrying with isolated build...")
                if configuration.coverage.enabled {
                    warnings.append(
                        "Build reuse fallback triggered an isolated rebuild for \(group.runtimeName) with code coverage enabled."
                    )
                }
                try removeItemIfPresent(at: xcresultURL)
                let fallbackDD = tmpDir.appendingPathComponent("DerivedData-fallback-\(slug)", isDirectory: true)
                effectiveDerivedDataPath = fallbackDD.path
                usedIndependentRebuild = true
                let fallbackBuildLog = logsDir.appendingPathComponent("build-\(slug).log")
                let fallbackBuildArgs = XcodebuildCommandBuilder.buildForTestingArguments(
                    container: configuration.container,
                    scheme: configuration.scheme,
                    configuration: configuration.buildConfiguration,
                    derivedDataPath: fallbackDD.path,
                    destinationUDID: group.deviceUDID,
                    enableCodeCoverage: configuration.coverage.enabled,
                    clonedSourcePackagesDirPath: sharedSourcePackagesDir.path
                )
                let fallbackBuildOut = try await processRunner.run(executable: xcodebuildPath, arguments: fallbackBuildArgs)
                try writeCombinedLog(fallbackBuildOut, to: fallbackBuildLog)

                if fallbackBuildOut.exitCode == 0 {
                    let reEnumOutcome = try await verifyRebuiltInventory(
                        group: group,
                        configuration: configuration,
                        derivedData: fallbackDD,
                        sharedSourcePackagesDir: sharedSourcePackagesDir,
                        slug: "fallback-\(slug)",
                        logsDir: logsDir,
                        tmpDir: tmpDir
                    )
                    warnings.append(contentsOf: reEnumOutcome.warnings)
                    if !reEnumOutcome.errors.isEmpty {
                        errors.append(contentsOf: reEnumOutcome.errors)
                        exitCodes.append(.discoveryFailure)
                        return makeFailedGroupOutcome(
                            group: group,
                            destination: destination,
                            entriesByID: entriesByID,
                            logPath: logURL.path,
                            xcresultPath: nil,
                            duration: Date().timeIntervalSince(groupStart),
                            warnings: warnings,
                            errors: errors,
                            exitCodes: exitCodes
                        )
                    }

                    let retryArgs = XcodebuildCommandBuilder.testWithoutBuildingArguments(
                        container: configuration.container,
                        scheme: configuration.scheme,
                        configuration: configuration.buildConfiguration,
                        derivedDataPath: fallbackDD.path,
                        destinationUDID: group.deviceUDID,
                        onlyTestingResponseFile: responseFileURL.path,
                        resultBundlePath: xcresultURL.path,
                        enableCodeCoverage: configuration.coverage.enabled,
                        clonedSourcePackagesDirPath: sharedSourcePackagesDir.path
                    )
                    testOutput = try await processRunner.run(executable: xcodebuildPath, arguments: retryArgs)
                    try writeCombinedLog(testOutput, to: logURL)
                } else {
                    errors.append("Fallback build failed for \(group.runtimeName) (exit \(fallbackBuildOut.exitCode)). See \(fallbackBuildLog.path).")
                    exitCodes.append(.buildFailure)
                    return makeFailedGroupOutcome(
                        group: group,
                        destination: destination,
                        entriesByID: entriesByID,
                        logPath: logURL.path,
                        xcresultPath: nil,
                        duration: Date().timeIntervalSince(groupStart),
                        warnings: warnings,
                        errors: errors,
                        exitCodes: exitCodes
                    )
                }
            }

            let xcresultExists = fileManager.fileExists(atPath: xcresultURL.path)
            guard xcresultExists else {
                errors.append("xcodebuild test-without-building exited with code \(testOutput.exitCode) without producing xcresult for \(group.runtimeName). See \(logURL.path).")
                exitCodes.append(.executionFailure)
                return makeFailedGroupOutcome(
                    group: group,
                    destination: destination,
                    entriesByID: entriesByID,
                    logPath: logURL.path,
                    xcresultPath: nil,
                    duration: Date().timeIntervalSince(groupStart),
                    warnings: warnings,
                    errors: errors,
                    exitCodes: exitCodes
                )
            }

            let parsedCases: [XCResultTestCase]
            if let preParsedCases {
                parsedCases = preParsedCases
            } else {
                do {
                    parsedCases = try await xcresultParser.parse(xcresultPath: xcresultURL.path)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    errors.append("Failed to parse xcresult for \(group.runtimeName): \(error)")
                    exitCodes.append(.reportingFailure)
                    return makeFailedGroupOutcome(
                        group: group,
                        destination: destination,
                        entriesByID: entriesByID,
                        logPath: logURL.path,
                        xcresultPath: xcresultURL.path,
                        duration: Date().timeIntervalSince(groupStart),
                        warnings: warnings,
                        errors: errors,
                        exitCodes: exitCodes,
                        derivedDataPath: effectiveDerivedDataPath,
                        usedIndependentRebuild: usedIndependentRebuild
                    )
                }
            }

            let groupedCases = Dictionary(grouping: parsedCases, by: \.canonicalIdentifier)
            var records: [TestExecutionRecord] = []
            var passed = 0
            var failed = 0
            var skipped = 0

            for testID in group.testIdentifiers {
                let entry = entriesByID[testID]
                let target = entry?.targetName ?? String(testID.split(separator: "/").first ?? "")
                let suite = entry?.suitePath.joined(separator: "/") ?? ""
                let requested = entry?.requestedConstraints ?? []

                if let matches = groupedCases[testID], !matches.isEmpty {
                    if matches.count > 1 {
                        warnings.append(
                            "Duplicate xcresult entries (\(matches.count)) for '\(testID)' on \(group.runtimeName); aggregated worst outcome."
                        )
                    }
                    let aggregated = aggregateCases(matches)
                    let status: ReportedTestStatus
                    var diagnostics = aggregated.messages
                    switch aggregated.outcome {
                    case .passed:
                        status = .passed
                        passed += 1
                    case .failed:
                        status = .failed
                        failed += 1
                        exitCodes.append(.testFailure)
                    case .skipped:
                        let skippedBySimphony = aggregated.messages.contains {
                            $0.contains(RuntimeConstraint.skipReasonPrefix)
                        }
                        if skippedBySimphony {
                            let reason = "Test '\(testID)' was skipped by Simphony .runtime(...) on \(group.runtimeName) despite being scheduled for it. Write .runtime(...) directly on @Test or @Suite."
                            status = .executionError
                            failed += 1
                            exitCodes.append(.executionFailure)
                            errors.append(reason)
                            diagnostics.insert(reason, at: 0)
                        } else {
                            status = .skipped
                            skipped += 1
                        }
                    }
                    records.append(
                        TestExecutionRecord(
                            identifier: testID,
                            target: target,
                            suite: suite,
                            requestedConstraints: requested,
                            effectiveRuntime: group.runtimeVersion,
                            destination: destination,
                            status: status,
                            durationSeconds: aggregated.durationSeconds,
                            diagnostics: diagnostics
                        )
                    )
                } else {
                    failed += 1
                    exitCodes.append(.executionFailure)
                    errors.append("Scheduled test '\(testID)' was missing from xcresult on \(group.runtimeName).")
                    records.append(
                        TestExecutionRecord(
                            identifier: testID,
                            target: target,
                            suite: suite,
                            requestedConstraints: requested,
                            effectiveRuntime: group.runtimeVersion,
                            destination: destination,
                            status: .executionError,
                            durationSeconds: 0,
                            diagnostics: ["Test was scheduled for \(group.runtimeName) but missing from xcresult."]
                        )
                    )
                }
            }

            let scheduledSet = Set(group.testIdentifiers)
            let unexpectedIDs = groupedCases.keys
                .filter { !scheduledSet.contains($0) }
                .sorted()

            for unexpectedID in unexpectedIDs {
                guard let matches = groupedCases[unexpectedID], !matches.isEmpty else { continue }
                let aggregated = aggregateCases(matches)
                let components = unexpectedID.split(separator: "/").map(String.init)
                let target = components.first ?? ""
                let suite = components.count > 2 ? components.dropFirst().dropLast().joined(separator: "/") : ""

                let status: ReportedTestStatus
                switch aggregated.outcome {
                case .passed:
                    status = .passed
                    passed += 1
                case .failed:
                    status = .failed
                    failed += 1
                    exitCodes.append(.testFailure)
                    errors.append("Unexpected test '\(unexpectedID)' failed on \(group.runtimeName).")
                case .skipped:
                    status = .skipped
                    skipped += 1
                }

                warnings.append(
                    "Unexpected test '\(unexpectedID)' was executed on \(group.runtimeName) outside the planned matrix (status: \(status.rawValue))."
                )
                records.append(
                    TestExecutionRecord(
                        identifier: unexpectedID,
                        target: target,
                        suite: suite,
                        requestedConstraints: ["unexpected"],
                        effectiveRuntime: group.runtimeVersion,
                        destination: destination,
                        status: status,
                        durationSeconds: aggregated.durationSeconds,
                        diagnostics: ["Executed outside planned matrix."] + aggregated.messages
                    )
                )
            }

            if testOutput.exitCode != 0, failed == 0 {
                errors.append("xcodebuild exited with code \(testOutput.exitCode) on \(group.runtimeName) with no recorded test failures. See \(logURL.path).")
                exitCodes.append(.executionFailure)
            }

            let summary = RuntimeSummary(
                runtimeVersion: group.runtimeVersion,
                runtimeName: group.runtimeName,
                destination: destination,
                passed: passed,
                failed: failed,
                skipped: skipped,
                durationSeconds: Date().timeIntervalSince(groupStart),
                logPath: logURL.path,
                xcresultPath: xcresultURL.path
            )

            let executionErrorCount = records.filter { $0.status == .executionError }.count
            let hasExecutionFailure = executionErrorCount > 0
                || exitCodes.contains(.executionFailure)
                || exitCodes.contains(.interrupted)
            let incompletenessReason: String? = if executionErrorCount > 0 {
                "\(executionErrorCount) scheduled test(s) failed to execute or were missing from xcresult"
            } else if exitCodes.contains(.executionFailure) {
                "xcodebuild exited with code \(testOutput.exitCode) without completing all tests"
            } else if exitCodes.contains(.interrupted) {
                "execution interrupted"
            } else {
                nil
            }

            return GroupRunOutcome(
                summary: summary,
                records: records,
                warnings: warnings,
                errors: errors,
                exitCodes: exitCodes,
                derivedDataPath: effectiveDerivedDataPath,
                usedIndependentRebuild: usedIndependentRebuild,
                executionIncomplete: hasExecutionFailure,
                incompletenessReason: incompletenessReason
            )
        } catch is CancellationError {
            errors.append("Execution interrupted on \(group.runtimeName).")
            exitCodes.append(.interrupted)
            return makeFailedGroupOutcome(
                group: group,
                destination: destination,
                entriesByID: entriesByID,
                logPath: logURL.path,
                xcresultPath: fileManager.fileExists(atPath: xcresultURL.path) ? xcresultURL.path : nil,
                duration: Date().timeIntervalSince(groupStart),
                warnings: warnings,
                errors: errors,
                exitCodes: exitCodes,
                derivedDataPath: effectiveDerivedDataPath,
                usedIndependentRebuild: usedIndependentRebuild
            )
        } catch {
            errors.append("Infrastructure error on \(group.runtimeName): \(error.localizedDescription)")
            exitCodes.append(.executionFailure)
            return makeFailedGroupOutcome(
                group: group,
                destination: destination,
                entriesByID: entriesByID,
                logPath: logURL.path,
                xcresultPath: fileManager.fileExists(atPath: xcresultURL.path) ? xcresultURL.path : nil,
                duration: Date().timeIntervalSince(groupStart),
                warnings: warnings,
                errors: errors,
                exitCodes: exitCodes,
                derivedDataPath: effectiveDerivedDataPath,
                usedIndependentRebuild: usedIndependentRebuild
            )
        }
    }

    private struct ReEnumerationCheckResult: Sendable {
        let warnings: [String]
        let errors: [String]
    }

    private func verifyRebuiltInventory(
        group: ExecutionGroup,
        configuration: SimphonyConfiguration,
        derivedData: URL,
        sharedSourcePackagesDir: URL,
        slug: String,
        logsDir: URL,
        tmpDir: URL
    ) async throws -> ReEnumerationCheckResult {
        let enumPath = tmpDir.appendingPathComponent("enumeration-\(slug).json").path
        try? FileManager.default.removeItem(atPath: enumPath)

        let args = XcodebuildCommandBuilder.enumerateTestsArguments(
            container: configuration.container,
            scheme: configuration.scheme,
            configuration: configuration.buildConfiguration,
            derivedDataPath: derivedData.path,
            destinationUDID: group.deviceUDID,
            outputPath: enumPath,
            clonedSourcePackagesDirPath: sharedSourcePackagesDir.path
        )
        let output = try await processRunner.run(executable: xcodebuildPath, arguments: args)
        let logURL = logsDir.appendingPathComponent("enumerate-\(slug).log")
        try? writeCombinedLog(output, to: logURL)

        guard output.exitCode == 0, FileManager.default.fileExists(atPath: enumPath) else {
            return ReEnumerationCheckResult(
                warnings: [],
                errors: ["Re-enumeration after rebuilding for \(group.runtimeName) failed (exit \(output.exitCode)). See \(logURL.path)."]
            )
        }

        let rebuiltInventory: XcodeTestInventory
        do {
            rebuiltInventory = try inventoryParser.parse(filePath: enumPath)
        } catch {
            return ReEnumerationCheckResult(
                warnings: [],
                errors: ["Failed to parse rebuilt inventory for \(group.runtimeName): \(error)"]
            )
        }

        let rebuiltEnabled = Set(rebuiltInventory.enabledIdentifiers)
        let missingAfterRebuild = group.testIdentifiers.filter { !rebuiltEnabled.contains($0) }
        if !missingAfterRebuild.isEmpty {
            let list = missingAfterRebuild.joined(separator: ", ")
            return ReEnumerationCheckResult(
                warnings: [],
                errors: ["Rebuilt artifact for \(group.runtimeName) is missing scheduled test(s): \(list)."]
            )
        }
        return ReEnumerationCheckResult(warnings: [], errors: [])
    }

    private func prepareIsolatedDerivedData(
        from sharedDerivedData: URL,
        slug: String,
        tmpDir: URL
    ) throws -> URL {
        let fileManager = FileManager.default
        let isolatedDD = tmpDir.appendingPathComponent("run-\(slug)-DerivedData", isDirectory: true)
        try? fileManager.removeItem(at: isolatedDD)

        let buildDir = isolatedDD.appendingPathComponent("Build", isDirectory: true)
        try fileManager.createDirectory(at: buildDir, withIntermediateDirectories: true)

        let sharedProducts = sharedDerivedData.appendingPathComponent("Build/Products", isDirectory: true)
        let linkedProducts = buildDir.appendingPathComponent("Products", isDirectory: true)
        if fileManager.fileExists(atPath: sharedProducts.path) {
            try fileManager.createSymbolicLink(at: linkedProducts, withDestinationURL: sharedProducts)
        }

        return isolatedDD
    }

    private func makeFailedGroupOutcome(
        group: ExecutionGroup,
        destination: ReportedDestination,
        entriesByID: [String: PlannedTestEntry],
        logPath: String,
        xcresultPath: String?,
        duration: Double,
        warnings: [String] = [],
        errors: [String],
        exitCodes: [SimphonyExitCode],
        derivedDataPath: String = "",
        usedIndependentRebuild: Bool = false
    ) -> GroupRunOutcome {
        let records = group.testIdentifiers.map { testID in
            let entry = entriesByID[testID]
            return TestExecutionRecord(
                identifier: testID,
                target: entry?.targetName ?? String(testID.split(separator: "/").first ?? ""),
                suite: entry?.suitePath.joined(separator: "/") ?? "",
                requestedConstraints: entry?.requestedConstraints ?? [],
                effectiveRuntime: group.runtimeVersion,
                destination: destination,
                status: .executionError,
                durationSeconds: 0,
                diagnostics: errors
            )
        }
        let summary = RuntimeSummary(
            runtimeVersion: group.runtimeVersion,
            runtimeName: group.runtimeName,
            destination: destination,
            passed: 0,
            failed: records.count,
            skipped: 0,
            durationSeconds: duration,
            logPath: logPath,
            xcresultPath: xcresultPath
        )
        return GroupRunOutcome(
            summary: summary,
            records: records,
            warnings: warnings,
            errors: errors,
            exitCodes: exitCodes,
            derivedDataPath: derivedDataPath,
            usedIndependentRebuild: usedIndependentRebuild,
            executionIncomplete: true,
            incompletenessReason: errors.first ?? "runtime group failed"
        )
    }

    private struct AggregatedCaseResult: Sendable {
        let outcome: TestCaseOutcome
        let durationSeconds: Double
        let messages: [String]
    }

    private func aggregateCases(_ matches: [XCResultTestCase]) -> AggregatedCaseResult {
        let outcome: TestCaseOutcome = if matches.contains(where: { $0.outcome == .failed }) {
            .failed
        } else if matches.contains(where: { $0.outcome == .passed }) {
            .passed
        } else {
            .skipped
        }
        let duration = matches.reduce(0.0) { $0 + $1.durationSeconds }
        let messages = matches.flatMap(\.messages)
        return AggregatedCaseResult(outcome: outcome, durationSeconds: duration, messages: messages)
    }

    private func runGroupsWithBoundedParallelism<T: Sendable>(
        groups: [ExecutionGroup],
        maxConcurrency: Int,
        operation: @escaping @Sendable (ExecutionGroup) async -> T
    ) async -> [T] {
        guard !groups.isEmpty else { return [] }
        if maxConcurrency <= 1 {
            var results: [T] = []
            results.reserveCapacity(groups.count)
            for group in groups {
                if Task.isCancelled {
                    break
                }
                await results.append(operation(group))
            }
            return results
        }

        return await withTaskGroup(of: T.self) { taskGroup in
            var iterator = groups.makeIterator()
            var inFlight = 0
            while inFlight < maxConcurrency, !Task.isCancelled, let next = iterator.next() {
                taskGroup.addTask { await operation(next) }
                inFlight += 1
            }

            var results: [T] = []
            results.reserveCapacity(groups.count)
            while let completed = await taskGroup.next() {
                results.append(completed)
                if !Task.isCancelled, let next = iterator.next() {
                    taskGroup.addTask { await operation(next) }
                }
            }
            return results
        }
    }

    // MARK: - Artifact Writing

    private func finalizeEarly(
        plan: ExecutionPlan,
        configuration: SimphonyConfiguration,
        outputDir: URL,
        exitCode: SimphonyExitCode,
        errors: [String],
        startTime: Date
    ) -> ExecutionOutcome {
        var allErrors = errors
        var observedExitCodes = [exitCode]

        do {
            try writeDataAtomically(plan.encodePrettyJSON(), to: outputDir.appendingPathComponent("plan.json"))
        } catch {
            allErrors.append("Failed to write plan.json: \(error.localizedDescription)")
            observedExitCodes.append(.reportingFailure)
        }

        var records: [TestExecutionRecord] = []
        if plan.hasMissingRuntimes {
            for entry in plan.entries where !entry.missingConstraints.isEmpty {
                for missing in entry.missingConstraints {
                    records.append(
                        TestExecutionRecord(
                            identifier: entry.identifier,
                            target: entry.targetName,
                            suite: entry.suitePath.joined(separator: "/"),
                            requestedConstraints: entry.requestedConstraints,
                            effectiveRuntime: nil,
                            missingConstraint: missing,
                            destination: nil,
                            status: .missingRuntime,
                            durationSeconds: 0,
                            diagnostics: ["Runtime '\(missing)' is not installed or has no compatible simulator."]
                        )
                    )
                }
            }
        }

        let warnings = plan.diagnostics
            .filter { $0.severity == .warning }
            .map(\.description)

        var resolvedExitCode = SimphonyExitCode.resolve(observedExitCodes)
        let duration = Date().timeIntervalSince(startTime)

        var report = SimphonyReport(
            validationMode: plan.validationMode,
            scheme: configuration.scheme,
            buildConfiguration: configuration.buildConfiguration,
            exitCode: resolvedExitCode,
            totalDurationSeconds: duration,
            runtimes: [],
            tests: records,
            missingRequirements: plan.missingRequirements,
            warnings: warnings,
            errors: allErrors
        )

        do {
            try writeReportsTransactionally(
                report: report,
                configuration: configuration,
                outputDir: outputDir
            )
        } catch {
            allErrors.append("Failed to write reports: \(error.localizedDescription)")
            observedExitCodes.append(.reportingFailure)
            resolvedExitCode = SimphonyExitCode.resolve(observedExitCodes)
            report = SimphonyReport(
                validationMode: plan.validationMode,
                scheme: configuration.scheme,
                buildConfiguration: configuration.buildConfiguration,
                exitCode: resolvedExitCode,
                totalDurationSeconds: duration,
                runtimes: [],
                tests: records,
                missingRequirements: plan.missingRequirements,
                warnings: warnings,
                errors: allErrors
            )
            if configuration.reportFormats.contains(.json), let jsonData = try? report.encodePrettyJSON() {
                try? writeDataAtomically(jsonData, to: outputDir.appendingPathComponent("report.json"))
            }
        }

        return ExecutionOutcome(plan: plan, report: report, exitCode: resolvedExitCode, outputDirectory: outputDir.path)
    }

    private struct PublishedCoveragePaths: Sendable {
        let combinedJSONPath: String?
        let coberturaXMLPath: String?
        let runtimeReportPaths: [String: String]

        static let empty = PublishedCoveragePaths(
            combinedJSONPath: nil,
            coberturaXMLPath: nil,
            runtimeReportPaths: [:]
        )
    }

    private func publishCoverageArtifacts(
        coverageResult: CoverageCollectionResult,
        configuration: SimphonyConfiguration,
        outputDir: URL
    ) throws -> PublishedCoveragePaths {
        let fileManager = FileManager.default
        let stagingID = UUID().uuidString
        let coverageDir = outputDir.appendingPathComponent("coverage", isDirectory: true)
        let runtimesDir = coverageDir.appendingPathComponent("runtimes", isDirectory: true)
        try fileManager.createDirectory(at: runtimesDir, withIntermediateDirectories: true)

        var stagedPairs: [(tempURL: URL, targetURL: URL)] = []
        var runtimePaths: [String: String] = [:]
        var combinedJSONPath: String?
        var coberturaXMLPath: String?

        defer {
            for pair in stagedPairs {
                try? fileManager.removeItem(at: pair.tempURL)
            }
        }

        for artifact in coverageResult.perRuntimeReports {
            let data = try artifact.report.encodePrettyJSON()
            let targetURL = runtimesDir.appendingPathComponent("\(artifact.slug).json")
            let tempURL = runtimesDir.appendingPathComponent(".\(artifact.slug).json.\(stagingID).tmp")
            try data.write(to: tempURL, options: .atomic)
            stagedPairs.append((tempURL, targetURL))
            runtimePaths[artifact.runtimeName] = targetURL.path
        }

        if configuration.coverage.formats.contains(.json) {
            let data = try coverageResult.combined.encodePrettyJSON()
            let targetURL = coverageDir.appendingPathComponent("combined.json")
            let tempURL = coverageDir.appendingPathComponent(".combined.json.\(stagingID).tmp")
            try data.write(to: tempURL, options: .atomic)
            stagedPairs.append((tempURL, targetURL))
            combinedJSONPath = targetURL.path
        }

        if configuration.coverage.formats.contains(.cobertura) {
            let xml = CoberturaReportFormatter().format(coverageResult.combined)
            let data = Data(xml.utf8)
            let targetURL = coverageDir.appendingPathComponent("cobertura.xml")
            let tempURL = coverageDir.appendingPathComponent(".cobertura.xml.\(stagingID).tmp")
            try data.write(to: tempURL, options: .atomic)
            stagedPairs.append((tempURL, targetURL))
            coberturaXMLPath = targetURL.path
        }

        for pair in stagedPairs {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: pair.targetURL.path, isDirectory: &isDirectory), isDirectory.boolValue {
                throw CocoaError(
                    .fileWriteUnknown,
                    userInfo: [NSLocalizedDescriptionKey: "Target coverage path '\(pair.targetURL.path)' is a directory."]
                )
            }
        }

        for pair in stagedPairs where Darwin.rename(pair.tempURL.path, pair.targetURL.path) != 0 {
            let reason = String(cString: strerror(errno))
            throw CocoaError(
                .fileWriteUnknown,
                userInfo: [NSLocalizedDescriptionKey: "Failed to publish '\(pair.targetURL.path)': \(reason)"]
            )
        }
        stagedPairs.removeAll()

        return PublishedCoveragePaths(
            combinedJSONPath: combinedJSONPath,
            coberturaXMLPath: coberturaXMLPath,
            runtimeReportPaths: runtimePaths
        )
    }

    private func writeReportsTransactionally(
        report: SimphonyReport,
        configuration: SimphonyConfiguration,
        outputDir: URL
    ) throws {
        let fileManager = FileManager.default
        let stagingID = UUID().uuidString
        var stagedPairs: [(tempURL: URL, targetURL: URL)] = []

        defer {
            for pair in stagedPairs {
                try? fileManager.removeItem(at: pair.tempURL)
            }
        }

        // Stage junit.xml before report.json so report.json is always published last.
        if configuration.reportFormats.contains(.junit) {
            let junitData = Data(JUnitReportFormatter().format(report).utf8)
            let targetURL = outputDir.appendingPathComponent("junit.xml")
            let tempURL = outputDir.appendingPathComponent(".junit.xml.\(stagingID).tmp")
            try junitData.write(to: tempURL, options: .atomic)
            stagedPairs.append((tempURL, targetURL))
        }

        if configuration.reportFormats.contains(.json) {
            let jsonData = try report.encodePrettyJSON()
            let targetURL = outputDir.appendingPathComponent("report.json")
            let tempURL = outputDir.appendingPathComponent(".report.json.\(stagingID).tmp")
            try jsonData.write(to: tempURL, options: .atomic)
            stagedPairs.append((tempURL, targetURL))
        }

        // Verify no target path is an existing directory before replacing any file.
        for pair in stagedPairs {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: pair.targetURL.path, isDirectory: &isDirectory), isDirectory.boolValue {
                throw CocoaError(
                    .fileWriteUnknown,
                    userInfo: [NSLocalizedDescriptionKey: "Target report path '\(pair.targetURL.path)' is a directory."]
                )
            }
        }

        for pair in stagedPairs where Darwin.rename(pair.tempURL.path, pair.targetURL.path) != 0 {
            let reason = String(cString: strerror(errno))
            throw CocoaError(
                .fileWriteUnknown,
                userInfo: [NSLocalizedDescriptionKey: "Failed to publish '\(pair.targetURL.path)': \(reason)"]
            )
        }
        stagedPairs.removeAll()
    }

    private func removeItemIfPresent(at url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return
        }
    }

    private func writeDataAtomically(_ data: Data, to targetURL: URL) throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDirectory), isDirectory.boolValue {
            throw CocoaError(
                .fileWriteUnknown,
                userInfo: [NSLocalizedDescriptionKey: "Target path '\(targetURL.path)' is a directory."]
            )
        }
        try data.write(to: targetURL, options: .atomic)
    }

    private func writeCombinedLog(_ output: ProcessOutput, to url: URL) throws {
        var combined = Data()
        combined.append(output.stdout)
        if !output.stderr.isEmpty {
            if !combined.isEmpty {
                combined.append(Data("\n--- STDERR ---\n".utf8))
            }
            combined.append(output.stderr)
        }
        try combined.write(to: url)
    }
}
