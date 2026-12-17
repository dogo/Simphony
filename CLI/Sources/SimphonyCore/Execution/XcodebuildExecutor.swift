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
    private let xcodebuildPath: String

    public init(
        processRunner: any ProcessRunning = SystemProcessRunner(),
        discoveryService: DiscoveryService = DiscoveryService(),
        catalogProvider: (any SimulatorCatalogProviding)? = nil,
        destinationProvider: (any SchemeDestinationProviding)? = nil,
        planner: ExecutionPlanner = ExecutionPlanner(),
        inventoryParser: XcodeInventoryParser = XcodeInventoryParser(),
        xcresultParser: XCResultParser? = nil,
        xcodebuildPath: String = "/usr/bin/xcodebuild"
    ) {
        self.processRunner = processRunner
        self.discoveryService = discoveryService
        self.catalogProvider = catalogProvider ?? SimctlClient(processRunner: processRunner)
        self.destinationProvider = destinationProvider
            ?? SchemeDestinationResolver(processRunner: processRunner, xcodebuildPath: xcodebuildPath)
        self.planner = planner
        self.inventoryParser = inventoryParser
        self.xcresultParser = xcresultParser ?? XCResultParser(processRunner: processRunner)
        self.xcodebuildPath = xcodebuildPath
    }

    public func execute(configuration: SimphonyConfiguration) async throws -> ExecutionOutcome {
        let startTime = Date()
        let fileManager = FileManager.default
        let outputDir = URL(fileURLWithPath: configuration.outputDirectory).standardizedFileURL
        let logsDir = outputDir.appendingPathComponent("logs", isDirectory: true)
        let xcresultsDir = outputDir.appendingPathComponent("xcresults", isDirectory: true)
        let tmpDir = outputDir.appendingPathComponent("tmp", isDirectory: true)

        try fileManager.createDirectory(at: logsDir, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: xcresultsDir, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let catalog = try await catalogProvider.loadCatalog()
        let eligibleUDIDs = try? await destinationProvider.eligibleDestinations(
            container: configuration.container,
            scheme: configuration.scheme,
            configuration: configuration.buildConfiguration
        )?.compatibleSimulatorUDIDs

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
            return try finalizeEarly(
                plan: fallbackProvisionalPlan,
                configuration: configuration,
                outputDir: outputDir,
                exitCode: .runtimeUnavailable,
                errors: errors,
                startTime: startTime
            )
        }

        // Step 1: build-for-testing into shared DerivedData
        let sharedDerivedData = tmpDir.appendingPathComponent("DerivedData", isDirectory: true)
        let buildLogURL = logsDir.appendingPathComponent("build.log")
        let buildArgs = XcodebuildCommandBuilder.buildForTestingArguments(
            container: configuration.container,
            scheme: configuration.scheme,
            configuration: configuration.buildConfiguration,
            derivedDataPath: sharedDerivedData.path,
            destinationUDID: buildDestinationUDID
        )

        let buildOutput = try await processRunner.run(executable: xcodebuildPath, arguments: buildArgs)
        try writeCombinedLog(buildOutput, to: buildLogURL)

        guard buildOutput.exitCode == 0 else {
            return try finalizeEarly(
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
            outputPath: enumerationPath
        )
        let enumOutput = try await processRunner.run(executable: xcodebuildPath, arguments: enumArgs)
        let enumLogURL = logsDir.appendingPathComponent("enumerate.log")
        try writeCombinedLog(enumOutput, to: enumLogURL)

        guard enumOutput.exitCode == 0, fileManager.fileExists(atPath: enumerationPath) else {
            return try finalizeEarly(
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
            return try finalizeEarly(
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
        try validatedPlan.encodePrettyJSON().write(to: outputDir.appendingPathComponent("plan.json"))

        if validatedPlan.hasDiscoveryErrors {
            let errors = validatedPlan.diagnostics
                .filter { $0.severity == .error }
                .map(\.description)
            return try finalizeEarly(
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
            return try finalizeEarly(
                plan: validatedPlan,
                configuration: configuration,
                outputDir: outputDir,
                exitCode: .runtimeUnavailable,
                errors: errors,
                startTime: startTime
            )
        }

        if validatedPlan.groups.isEmpty {
            return try finalizeEarly(
                plan: validatedPlan,
                configuration: configuration,
                outputDir: outputDir,
                exitCode: validatedPlan.plannedExitCode,
                errors: [],
                startTime: startTime
            )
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
                sharedDerivedData: sharedDerivedData,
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
        var allWarnings: [String] = validatedPlan.diagnostics
            .filter { $0.severity == .warning }
            .map(\.description)
        var allErrors: [String] = []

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
                            destination: nil,
                            status: .missingRuntime,
                            durationSeconds: 0,
                            diagnostics: ["Runtime '\(missing)' is not installed or has no compatible simulator."]
                        )
                    )
                }
            }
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
                let lhsRuntime = lhs.effectiveRuntime?.description ?? ""
                let rhsRuntime = rhs.effectiveRuntime?.description ?? ""
                if lhsRuntime != rhsRuntime {
                    return lhsRuntime < rhsRuntime
                }
                return lhs.identifier < rhs.identifier
            },
            missingRequirements: validatedPlan.missingRequirements,
            warnings: allWarnings,
            errors: allErrors
        )

        do {
            try writeReports(report: report, configuration: configuration, outputDir: outputDir)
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
                warnings: allWarnings,
                errors: allErrors
            )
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
    }

    private func executeGroup(
        group: ExecutionGroup,
        configuration: SimphonyConfiguration,
        sharedDerivedData: URL,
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

        do {
            let responseContent = group.testIdentifiers.joined(separator: "\n") + "\n"
            try responseContent.write(to: responseFileURL, atomically: true, encoding: .utf8)
            try? fileManager.removeItem(at: xcresultURL)

            let groupDerivedData: URL
            if !configuration.reuseBuild {
                groupDerivedData = tmpDir.appendingPathComponent("DerivedData-\(slug)", isDirectory: true)
                let groupBuildLogURL = logsDir.appendingPathComponent("build-\(slug).log")
                let groupBuildArgs = XcodebuildCommandBuilder.buildForTestingArguments(
                    container: configuration.container,
                    scheme: configuration.scheme,
                    configuration: configuration.buildConfiguration,
                    derivedDataPath: groupDerivedData.path,
                    destinationUDID: group.deviceUDID
                )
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
                resultBundlePath: xcresultURL.path
            )

            var testOutput = try await processRunner.run(executable: xcodebuildPath, arguments: testArgs)
            try writeCombinedLog(testOutput, to: logURL)

            // Fallback: if reusing a build failed to even produce an xcresult, retry with an isolated build for this runtime.
            if testOutput.exitCode != 0,
               !fileManager.fileExists(atPath: xcresultURL.path),
               configuration.reuseBuild {
                let fallbackDD = tmpDir.appendingPathComponent("DerivedData-fallback-\(slug)", isDirectory: true)
                let fallbackBuildLog = logsDir.appendingPathComponent("build-\(slug).log")
                let fallbackBuildArgs = XcodebuildCommandBuilder.buildForTestingArguments(
                    container: configuration.container,
                    scheme: configuration.scheme,
                    configuration: configuration.buildConfiguration,
                    derivedDataPath: fallbackDD.path,
                    destinationUDID: group.deviceUDID
                )
                let fallbackBuildOut = try await processRunner.run(executable: xcodebuildPath, arguments: fallbackBuildArgs)
                try writeCombinedLog(fallbackBuildOut, to: fallbackBuildLog)

                if fallbackBuildOut.exitCode == 0 {
                    let retryArgs = XcodebuildCommandBuilder.testWithoutBuildingArguments(
                        container: configuration.container,
                        scheme: configuration.scheme,
                        configuration: configuration.buildConfiguration,
                        derivedDataPath: fallbackDD.path,
                        destinationUDID: group.deviceUDID,
                        onlyTestingResponseFile: responseFileURL.path,
                        resultBundlePath: xcresultURL.path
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
                    errors: errors,
                    exitCodes: exitCodes
                )
            }

            let parsedCases: [XCResultTestCase]
            do {
                parsedCases = try await xcresultParser.parse(xcresultPath: xcresultURL.path)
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
                    errors: errors,
                    exitCodes: exitCodes
                )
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
                    switch aggregated.outcome {
                    case .passed:
                        status = .passed
                        passed += 1
                    case .failed:
                        status = .failed
                        failed += 1
                        exitCodes.append(.testFailure)
                    case .skipped:
                        status = .skipped
                        skipped += 1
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
                            diagnostics: aggregated.messages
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

            return GroupRunOutcome(
                summary: summary,
                records: records,
                warnings: warnings,
                errors: errors,
                exitCodes: exitCodes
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
                errors: errors,
                exitCodes: exitCodes
            )
        }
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
        errors: [String],
        exitCodes: [SimphonyExitCode]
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
        return GroupRunOutcome(summary: summary, records: records, warnings: [], errors: errors, exitCodes: exitCodes)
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
                await results.append(operation(group))
            }
            return results
        }

        return await withTaskGroup(of: T.self) { taskGroup in
            var iterator = groups.makeIterator()
            var inFlight = 0
            while inFlight < maxConcurrency, let next = iterator.next() {
                taskGroup.addTask { await operation(next) }
                inFlight += 1
            }

            var results: [T] = []
            results.reserveCapacity(groups.count)
            while let completed = await taskGroup.next() {
                results.append(completed)
                if let next = iterator.next() {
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
    ) throws -> ExecutionOutcome {
        try plan.encodePrettyJSON().write(to: outputDir.appendingPathComponent("plan.json"))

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

        let report = SimphonyReport(
            validationMode: plan.validationMode,
            scheme: configuration.scheme,
            buildConfiguration: configuration.buildConfiguration,
            exitCode: exitCode,
            totalDurationSeconds: Date().timeIntervalSince(startTime),
            runtimes: [],
            tests: records,
            missingRequirements: plan.missingRequirements,
            warnings: warnings,
            errors: errors
        )
        try writeReports(report: report, configuration: configuration, outputDir: outputDir)
        return ExecutionOutcome(plan: plan, report: report, exitCode: exitCode, outputDirectory: outputDir.path)
    }

    private func writeReports(
        report: SimphonyReport,
        configuration: SimphonyConfiguration,
        outputDir: URL
    ) throws {
        if configuration.reportFormats.contains(.json) {
            let jsonData = try report.encodePrettyJSON()
            try jsonData.write(to: outputDir.appendingPathComponent("report.json"))
        }
        if configuration.reportFormats.contains(.junit) {
            let junitXML = JUnitReportFormatter().format(report)
            try junitXML.write(
                to: outputDir.appendingPathComponent("junit.xml"),
                atomically: true,
                encoding: .utf8
            )
        }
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
