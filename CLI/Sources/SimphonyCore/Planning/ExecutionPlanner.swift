import Foundation
import SimphonyModel

public struct ExecutionPlanner: Sendable {
    private let selector: SimulatorSelector

    public init(selector: SimulatorSelector = SimulatorSelector()) {
        self.selector = selector
    }

    public func plan(
        discovery: DiscoveryReport,
        catalog: SimulatorCatalog,
        configuration: SimphonyConfiguration,
        eligibleDeviceUDIDs: Set<String>? = nil
    ) throws -> ExecutionPlan {
        let filteredTests = applyTestFilters(
            discovery.tests,
            onlyTesting: configuration.onlyTesting,
            skipTesting: configuration.skipTesting
        )
        let relevantDiagnostics = filterDiagnostics(
            discovery.diagnostics,
            allTests: discovery.tests,
            filteredTests: filteredTests,
            onlyTesting: configuration.onlyTesting,
            skipTesting: configuration.skipTesting
        )
        let hasRelevantDiscoveryErrors = relevantDiagnostics.contains { $0.severity == .error }

        if filteredTests.isEmpty && !hasRelevantDiscoveryErrors {
            throw ConfigurationError.emptySelectionAfterFilters
        }

        let runtimeFilterConstraint: RuntimeConstraint? = configuration.runtimeFilters.isEmpty
            ? nil
            : RuntimeConstraint(configuration.runtimeFilters)

        let hasUnconstrainedSelected = filteredTests.contains { $0.effectiveConstraint == nil }

        let resolvedDefaultDescription: String?
        let implicitDefaultSimulator: SelectedSimulator?

        if let explicitDefault = configuration.defaultRuntime {
            resolvedDefaultDescription = explicitDefault.description
            implicitDefaultSimulator = nil
        } else if hasUnconstrainedSelected {
            let selected = selector.selectLatestAvailable(
                in: catalog,
                allowedRuntimes: configuration.runtimeFilters.isEmpty ? nil : configuration.runtimeFilters,
                requestedDevice: configuration.requestedDevice,
                preferredDevices: configuration.preferredDevices,
                eligibleDeviceUDIDs: eligibleDeviceUDIDs
            )
            implicitDefaultSimulator = selected
            resolvedDefaultDescription = selected.map { "\($0.runtime.platform) \($0.runtime.version) (implicit)" }
        } else {
            resolvedDefaultDescription = nil
            implicitDefaultSimulator = nil
        }

        var groupAccumulator: [String: (SelectedSimulator, Set<String>)] = [:]
        var missingByConstraint: [String: Set<String>] = [:]
        var entries: [PlannedTestEntry] = []

        var totalScheduledOrMissing = 0

        for test in filteredTests {
            var scheduledDestinations: [SelectedSimulator] = []
            var seenRuntimeIDs: Set<String> = []
            var missingConstraints: [String] = []
            var filteredOutConstraints: [String] = []
            let requestedDescriptions: [String]
            let isUnconstrained = test.effectiveConstraint == nil

            if let constraint = test.effectiveConstraint {
                requestedDescriptions = constraint.versions.map(\.description)

                var activeRequirements: [RuntimeVersion] = []
                if let runtimeFilterConstraint {
                    for alternative in constraint.versions {
                        let intersected = RuntimeConstraint(alternative).intersecting(runtimeFilterConstraint)
                        if intersected.isEmpty {
                            filteredOutConstraints.append(alternative.description)
                        } else {
                            for version in intersected.versions where !activeRequirements.contains(version) {
                                activeRequirements.append(version)
                            }
                        }
                    }
                } else {
                    activeRequirements = constraint.versions
                }

                for requirement in activeRequirements {
                    if let selected = selector.select(
                        for: requirement,
                        in: catalog,
                        requestedDevice: configuration.requestedDevice,
                        preferredDevices: configuration.preferredDevices,
                        eligibleDeviceUDIDs: eligibleDeviceUDIDs
                    ) {
                        if seenRuntimeIDs.insert(selected.runtime.identifier).inserted {
                            scheduledDestinations.append(selected)
                        }
                    } else {
                        let label = requirement.description
                        if !missingConstraints.contains(label) {
                            missingConstraints.append(label)
                        }
                        missingByConstraint[label, default: []].insert(test.identifier)
                    }
                }
            } else {
                // Unconstrained test -> uses explicit or implicit default runtime.
                if let explicitDefault = configuration.defaultRuntime {
                    requestedDescriptions = [explicitDefault.description]
                    let activeVersions: [RuntimeVersion]
                    if let runtimeFilterConstraint {
                        let intersected = RuntimeConstraint(explicitDefault).intersecting(runtimeFilterConstraint)
                        if intersected.isEmpty {
                            filteredOutConstraints.append(explicitDefault.description)
                            activeVersions = []
                        } else {
                            activeVersions = intersected.versions
                        }
                    } else {
                        activeVersions = [explicitDefault]
                    }

                    if !activeVersions.isEmpty {
                        if let selected = selector.selectLatestAvailable(
                            in: catalog,
                            allowedRuntimes: activeVersions,
                            requestedDevice: configuration.requestedDevice,
                            preferredDevices: configuration.preferredDevices,
                            eligibleDeviceUDIDs: eligibleDeviceUDIDs
                        ) {
                            if seenRuntimeIDs.insert(selected.runtime.identifier).inserted {
                                scheduledDestinations.append(selected)
                            }
                        } else {
                            let label = activeVersions.count == 1
                                ? activeVersions[0].description
                                : activeVersions.map(\.description).joined(separator: ", ")
                            if !missingConstraints.contains(label) {
                                missingConstraints.append(label)
                            }
                            missingByConstraint[label, default: []].insert(test.identifier)
                        }
                    }
                } else {
                    // Implicit default
                    requestedDescriptions = ["default"]
                    if let implicitDefaultSimulator {
                        seenRuntimeIDs.insert(implicitDefaultSimulator.runtime.identifier)
                        scheduledDestinations.append(implicitDefaultSimulator)
                    } else {
                        let label: String = if configuration.runtimeFilters.isEmpty {
                            "iOS (default)"
                        } else {
                            configuration.runtimeFilters.map(\.description).joined(separator: ", ")
                        }
                        missingConstraints.append(label)
                        missingByConstraint[label, default: []].insert(test.identifier)
                    }
                }
            }

            for selected in scheduledDestinations {
                let key = selected.runtime.identifier
                var existing = groupAccumulator[key] ?? (selected, [])
                existing.1.insert(test.identifier)
                groupAccumulator[key] = existing
            }

            let status: PlannedTestStatus = if !scheduledDestinations.isEmpty && missingConstraints.isEmpty {
                .scheduled
            } else if !scheduledDestinations.isEmpty && !missingConstraints.isEmpty {
                .partiallyScheduled
            } else if !missingConstraints.isEmpty {
                .missingRuntime
            } else {
                .filteredOut
            }

            if !scheduledDestinations.isEmpty || !missingConstraints.isEmpty {
                totalScheduledOrMissing += 1
            }

            let sortedScheduledVersions = scheduledDestinations
                .map(\.runtime.version)
                .sorted()

            entries.append(
                PlannedTestEntry(
                    identifier: test.identifier,
                    targetName: test.targetName,
                    suitePath: test.suitePath,
                    isUnconstrained: isUnconstrained,
                    requestedConstraints: requestedDescriptions,
                    scheduledRuntimes: sortedScheduledVersions,
                    missingConstraints: missingConstraints,
                    filteredOutConstraints: filteredOutConstraints,
                    status: status
                )
            )
        }

        if totalScheduledOrMissing == 0, !hasRelevantDiscoveryErrors {
            throw ConfigurationError.emptySelectionAfterFilters
        }

        let groups = groupAccumulator.values
            .map { selected, testIDs in
                ExecutionGroup(
                    runtimeVersion: selected.runtime.version,
                    runtimeIdentifier: selected.runtime.identifier,
                    runtimeName: selected.runtime.name,
                    deviceName: selected.device.name,
                    deviceUDID: selected.device.udid,
                    testIdentifiers: testIDs.sorted()
                )
            }
            .sorted { lhs, rhs in
                if lhs.runtimeVersion != rhs.runtimeVersion {
                    return lhs.runtimeVersion < rhs.runtimeVersion
                }
                return lhs.runtimeIdentifier < rhs.runtimeIdentifier
            }

        let missingRequirements = missingByConstraint
            .map { constraint, testIDs in
                MissingRuntimeRequirement(
                    requestedConstraint: constraint,
                    testIdentifiers: testIDs.sorted()
                )
            }
            .sorted { $0.requestedConstraint < $1.requestedConstraint }

        return ExecutionPlan(
            validationMode: discovery.validationMode,
            scheme: configuration.scheme,
            buildConfiguration: configuration.buildConfiguration,
            defaultRuntimeDescription: resolvedDefaultDescription,
            missingRuntimePolicy: configuration.missingRuntimePolicy,
            groups: groups,
            entries: entries.sorted { $0.identifier < $1.identifier },
            missingRequirements: missingRequirements,
            diagnostics: relevantDiagnostics
        )
    }

    private func filterDiagnostics(
        _ diagnostics: [DiscoveryDiagnostic],
        allTests: [DiscoveredTest],
        filteredTests: [DiscoveredTest],
        onlyTesting: [String],
        skipTesting: [String]
    ) -> [DiscoveryDiagnostic] {
        guard !onlyTesting.isEmpty || !skipTesting.isEmpty else {
            return diagnostics
        }

        return diagnostics.filter { diagnostic in
            guard let scope = diagnostic.scopeIdentifier else {
                return true
            }
            if !onlyTesting.isEmpty {
                let matched = onlyTesting.contains { filter in
                    matchesFilter(identifier: scope, filter: filter)
                        || matchesFilter(identifier: filter, filter: scope)
                }
                if !matched {
                    return false
                }
            }
            if !skipTesting.isEmpty {
                let excluded = skipTesting.contains { filter in
                    matchesFilter(identifier: scope, filter: filter)
                }
                if excluded {
                    return false
                }
            }
            // If static discovery had tests under this suite/test scope and every single one was filtered out,
            // drop the scoped diagnostic so excluded suites do not contaminate the active selection.
            let hadTestsInScope = allTests.contains { matchesFilter(identifier: $0.identifier, filter: scope) }
            if hadTestsInScope {
                let hasRemainingTestsInScope = filteredTests.contains {
                    matchesFilter(identifier: $0.identifier, filter: scope)
                }
                if !hasRemainingTestsInScope {
                    return false
                }
            }
            return true
        }
    }

    private func applyTestFilters(
        _ tests: [DiscoveredTest],
        onlyTesting: [String],
        skipTesting: [String]
    ) -> [DiscoveredTest] {
        tests.filter { test in
            if !onlyTesting.isEmpty {
                let matched = onlyTesting.contains { matchesFilter(identifier: test.identifier, filter: $0) }
                if !matched {
                    return false
                }
            }
            if !skipTesting.isEmpty {
                let excluded = skipTesting.contains { matchesFilter(identifier: test.identifier, filter: $0) }
                if excluded {
                    return false
                }
            }
            return true
        }
    }

    private func matchesFilter(identifier: String, filter: String) -> Bool {
        let trimmed = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return identifier == trimmed || identifier.hasPrefix(trimmed + "/")
    }
}
