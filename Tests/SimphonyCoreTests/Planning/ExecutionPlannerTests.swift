import SimphonyCore
import SimphonyModel
import Testing

@Suite("ExecutionPlanner")
struct ExecutionPlannerTests {
    private let planner = ExecutionPlanner()

    private func makeCatalog(versions: [OSVersion]) -> SimulatorCatalog {
        var runtimes: [InstalledRuntime] = []
        var devices: [InstalledDevice] = []
        let deviceTypes = [
            InstalledDeviceType(
                identifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
                name: "iPhone 17",
                productFamily: "iPhone"
            ),
        ]

        for version in versions {
            let id = "com.apple.CoreSimulator.SimRuntime.iOS-\(version.major)-\(version.minor)-\(version.patch)"
            runtimes.append(
                InstalledRuntime(
                    identifier: id,
                    platform: .iOS,
                    version: version,
                    name: "iOS \(version.major).\(version.minor)",
                    isAvailable: true
                )
            )
            devices.append(
                InstalledDevice(
                    udid: "UDID-\(version.major)-\(version.minor)-\(version.patch)",
                    name: "iPhone 17",
                    deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
                    runtimeIdentifier: id,
                    state: "Shutdown",
                    isAvailable: true
                )
            )
        }

        return SimulatorCatalog(runtimes: runtimes, devices: devices, deviceTypes: deviceTypes)
    }

    private func makeTest(
        _ identifier: String,
        constraint: RuntimeConstraint?
    ) -> DiscoveredTest {
        DiscoveredTest(
            identifier: identifier,
            targetName: "AppTests",
            suitePath: ["Suite"],
            functionSignature: String(identifier.split(separator: "/").last ?? ""),
            isParameterized: false,
            effectiveConstraint: constraint,
            location: nil
        )
    }

    @Test("Selects latest-patch per constraint, resolves implicit default, and deduplicates overlapping constraints")
    func latestPatchImplicitDefaultAndDeduplication() throws {
        let catalog = makeCatalog(versions: [
            OSVersion(major: 18, minor: 0),
            OSVersion(major: 18, minor: 2),
            OSVersion(major: 18, minor: 5),
            OSVersion(major: 26, minor: 0),
            OSVersion(major: 26, minor: 2),
        ])

        let discovery = DiscoveryReport(
            validationMode: .provisional,
            tests: [
                makeTest("AppTests/Suite/both()", constraint: RuntimeConstraint(.iOS(18), .iOS(26))),
                makeTest("AppTests/Suite/overlapping()", constraint: RuntimeConstraint(.iOS(26), .iOS(26, 2))),
                makeTest("AppTests/Suite/unconstrained()", constraint: nil),
            ],
            diagnostics: []
        )

        let config = SimphonyConfiguration(container: .project("App.xcodeproj"), scheme: "AppTests")
        let plan = try planner.plan(discovery: discovery, catalog: catalog, configuration: config)

        #expect(plan.validationMode == .provisional)
        #expect(plan.plannedExitCode == .success)
        #expect(plan.groups.map(\.runtimeVersion) == [
            OSVersion(major: 18, minor: 5),
            OSVersion(major: 26, minor: 2),
        ])
        #expect(plan.groups[0].testIdentifiers == ["AppTests/Suite/both()"])
        #expect(plan.groups[1].testIdentifiers == [
            "AppTests/Suite/both()",
            "AppTests/Suite/overlapping()",
            "AppTests/Suite/unconstrained()",
        ])

        let formatted = PlanMatrixFormatter().format(plan)
        #expect(formatted.contains("PROVISIONAL"))
        #expect(formatted.contains("iOS 18.5.0"))
        #expect(formatted.contains("iOS 26.2.0"))
    }

    @Test("Does not require default runtime when no unconstrained tests are selected")
    func noDefaultRequiredWhenAllTestsConstrained() throws {
        let catalog = makeCatalog(versions: [OSVersion(major: 26, minor: 0)])
        let discovery = DiscoveryReport(
            validationMode: .validated,
            tests: [makeTest("AppTests/Suite/only26()", constraint: RuntimeConstraint(.iOS(26)))],
            diagnostics: []
        )

        let config = SimphonyConfiguration(container: .project("App.xcodeproj"), scheme: "AppTests")
        let plan = try planner.plan(discovery: discovery, catalog: catalog, configuration: config)

        #expect(plan.defaultRuntimeDescription == nil)
        #expect(plan.plannedExitCode == .success)
    }

    @Test("Runtime filter excludes missing runtimes without triggering exit 3 or exit 8")
    func runtimeFilterPreventsFalseMissingRuntime() throws {
        // Only iOS 26.0 is installed; iOS 18 is NOT installed.
        let catalog = makeCatalog(versions: [OSVersion(major: 26, minor: 0)])
        let discovery = DiscoveryReport(
            validationMode: .validated,
            tests: [
                makeTest("AppTests/Suite/dual()", constraint: RuntimeConstraint(.iOS(18), .iOS(26))),
                makeTest("AppTests/Suite/unconstrained()", constraint: nil),
            ],
            diagnostics: []
        )

        // Explicit default is 18, filter is 26 -> unconstrained is filteredOut (NO silent remapping!),
        // and dual() schedules only 26 without reporting iOS 18 as missing!
        let config = SimphonyConfiguration(
            container: .project("App.xcodeproj"),
            scheme: "AppTests",
            defaultRuntime: .iOS(18),
            runtimeFilters: [.iOS(26)],
            missingRuntimePolicy: .fail
        )

        let plan = try planner.plan(discovery: discovery, catalog: catalog, configuration: config)
        #expect(plan.plannedExitCode == .success)
        #expect(plan.missingRequirements.isEmpty)
        #expect(plan.groups.count == 1)
        #expect(plan.groups[0].testIdentifiers == ["AppTests/Suite/dual()"])

        let unconstrainedEntry = try #require(plan.entries.first { $0.identifier == "AppTests/Suite/unconstrained()" })
        #expect(unconstrainedEntry.status == .filteredOut)
    }

    @Test("Missing runtime returns exit 3 under fail policy and exit 8 under skip policy")
    func missingRuntimeFailVsSkipPolicies() throws {
        let catalog = makeCatalog(versions: [OSVersion(major: 26, minor: 0)])
        let discovery = DiscoveryReport(
            validationMode: .validated,
            tests: [
                makeTest("AppTests/Suite/dual()", constraint: RuntimeConstraint(.iOS(18), .iOS(26))),
            ],
            diagnostics: []
        )

        let failConfig = SimphonyConfiguration(
            container: .project("App.xcodeproj"),
            scheme: "AppTests",
            missingRuntimePolicy: .fail
        )
        let failPlan = try planner.plan(discovery: discovery, catalog: catalog, configuration: failConfig)
        #expect(failPlan.plannedExitCode == .runtimeUnavailable)
        #expect(failPlan.missingRequirements.map(\.requestedConstraint) == ["iOS 18"])

        let skipConfig = SimphonyConfiguration(
            container: .project("App.xcodeproj"),
            scheme: "AppTests",
            missingRuntimePolicy: .skip
        )
        let skipPlan = try planner.plan(discovery: discovery, catalog: catalog, configuration: skipConfig)
        #expect(skipPlan.plannedExitCode == .incompleteCoverage)
        #expect(skipPlan.groups.count == 1)
        #expect(skipPlan.groups[0].runtimeVersion == OSVersion(major: 26, minor: 0))
    }

    @Test("Throws emptySelectionAfterFilters (exit 2) when filters exclude all tests")
    func emptySelectionThrowsConfigurationError() {
        let catalog = makeCatalog(versions: [OSVersion(major: 26, minor: 0)])
        let discovery = DiscoveryReport(
            validationMode: .validated,
            tests: [makeTest("AppTests/Suite/ios18Only()", constraint: RuntimeConstraint(.iOS(18)))],
            diagnostics: []
        )

        let config = SimphonyConfiguration(
            container: .project("App.xcodeproj"),
            scheme: "AppTests",
            runtimeFilters: [.iOS(26)]
        )

        #expect(throws: ConfigurationError.emptySelectionAfterFilters) {
            try planner.plan(discovery: discovery, catalog: catalog, configuration: config)
        }
    }
}
