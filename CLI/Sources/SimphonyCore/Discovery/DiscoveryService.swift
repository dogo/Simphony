import SimphonyModel

public struct DiscoveryService: Sendable {
    private let projectResolver: ProjectResolver
    private let scanner: SwiftSyntaxScanner
    private let traitResolver: TraitResolver
    private let correlator: TestCorrelator

    public init(
        projectResolver: ProjectResolver = ProjectResolver(),
        scanner: SwiftSyntaxScanner = SwiftSyntaxScanner(),
        traitResolver: TraitResolver = TraitResolver(),
        correlator: TestCorrelator = TestCorrelator()
    ) {
        self.projectResolver = projectResolver
        self.scanner = scanner
        self.traitResolver = traitResolver
        self.correlator = correlator
    }

    public func discoverProvisional(
        container: ProjectContainer,
        scheme: String
    ) throws -> DiscoveryReport {
        try discover(container: container, scheme: scheme, inventory: nil)
    }

    public func discoverValidated(
        container: ProjectContainer,
        scheme: String,
        inventory: XcodeTestInventory
    ) throws -> DiscoveryReport {
        try discover(container: container, scheme: scheme, inventory: inventory)
    }

    private func discover(
        container: ProjectContainer,
        scheme: String,
        inventory: XcodeTestInventory?
    ) throws -> DiscoveryReport {
        let resolvedProject = try projectResolver.resolve(container: container, scheme: scheme)

        var allSuites: [ScannedSuite] = []
        var allTests: [ScannedTest] = []
        var scanDiagnostics: [DiscoveryDiagnostic] = []
        var allInheritedClasses: [ScannedInheritedClass] = []

        for target in resolvedProject.testTargets {
            let result = try scanner.scan(filePaths: target.sourceFiles, targetName: target.name)
            allSuites.append(contentsOf: result.suites)
            allTests.append(contentsOf: result.tests)
            scanDiagnostics.append(contentsOf: result.diagnostics)
            allInheritedClasses.append(contentsOf: result.inheritedClasses)
        }

        let combinedScan = ScanResult(
            suites: allSuites,
            tests: allTests,
            diagnostics: scanDiagnostics,
            inheritedClasses: allInheritedClasses
        )
        let resolvedTraits = traitResolver.resolve(from: combinedScan)

        return correlator.correlate(
            staticResult: resolvedTraits,
            inventory: inventory,
            priorDiagnostics: resolvedProject.diagnostics
        )
    }
}
