import Foundation
import SimphonyCore
import SimphonyModel
import Testing

private struct StaticSwiftPackageDescriber: SwiftPackageDescribing {
    let description: SwiftPackageDescription

    func describe(packageDirectory: String) throws -> SwiftPackageDescription {
        description
    }
}

@Suite("Swift Package Discovery")
struct SwiftPackageDiscoveryTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Discovery
            .deletingLastPathComponent() // SimphonyCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // CLI
            .deletingLastPathComponent() // repo root
    }

    private static var fixturePackageDir: URL {
        repoRoot.appendingPathComponent("Fixtures/SwiftPackage", isDirectory: true)
    }

    @Test("Computes Xcode auto-generated testable scheme names for 0, 1, and multiple products")
    func defaultTestableSchemeNaming() {
        let zeroProducts = SwiftPackageDescription(name: "ZeroPkg", path: "/tmp/ZeroPkg", products: [])
        #expect(zeroProducts.defaultTestableSchemeName == "ZeroPkg-Package")

        let oneProduct = SwiftPackageDescription(
            name: "SinglePkg",
            path: "/tmp/SinglePkg",
            products: [SwiftPackageProduct(name: "CustomProductName", targets: ["Core"])]
        )
        #expect(oneProduct.defaultTestableSchemeName == "SinglePkg")

        let twoProducts = SwiftPackageDescription(
            name: "MultiPkg",
            path: "/tmp/MultiPkg",
            products: [
                SwiftPackageProduct(name: "LibA", targets: ["LibA"]),
                SwiftPackageProduct(name: "LibB", targets: ["LibB"]),
            ]
        )
        #expect(twoProducts.defaultTestableSchemeName == "MultiPkg-Package")
    }

    @Test("Ignores macro and plugin products when inferring the scheme", arguments: [
        (#"{ "name": "Extra", "targets": ["Extra"], "type": { "macro": null } }"#, "Kit"),
        (#"{ "name": "Extra", "targets": ["Extra"], "type": { "plugin": null } }"#, "Kit"),
        (#"{ "name": "Extra", "targets": ["Extra"], "type": { "executable": null } }"#, "Kit-Package"),
        (#"{ "name": "Extra", "targets": ["Extra"], "type": { "library": ["automatic"] } }"#, "Kit-Package"),
    ])
    func schemeNamingIgnoresMacrosAndPlugins(extraProduct: String, expectedScheme: String) throws {
        let json = """
        {
          "name": "Kit",
          "path": "/tmp/Kit",
          "products": [
            { "name": "Kit", "targets": ["Kit"], "type": { "library": ["automatic"] } },
            \(extraProduct)
          ],
          "targets": []
        }
        """
        let decoded = try SystemSwiftPackageDescriber.decodeDescription(from: Data(json.utf8), packageDirectory: "/tmp/Kit")
        #expect(decoded.defaultTestableSchemeName == expectedScheme)
    }

    @Test("Normalizes package directory and Package.swift file paths")
    func normalizesPackagePaths() {
        #expect(SwiftPackageInspector.normalizePackageDirectory("Package.swift") == ".")
        #expect(SwiftPackageInspector.normalizePackageDirectory("Fixtures/SwiftPackage/Package.swift") == "Fixtures/SwiftPackage")
        #expect(SwiftPackageInspector.normalizePackageDirectory("/abs/path/MyPkg/Package.swift") == "/abs/path/MyPkg")
        #expect(SwiftPackageInspector.normalizePackageDirectory("/abs/path/MyPkg/") == "/abs/path/MyPkg")
        #expect(SwiftPackageInspector.normalizePackageDirectory(".") == ".")
    }

    @Test("Auto-detects standalone Package.swift and ignores directories with Xcode containers")
    func autoDetectsStandalonePackages() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-autodetect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let emptyDir = base.appendingPathComponent("Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        #expect(SwiftPackageInspector.autoDetectPackageDirectory(in: emptyDir.path) == nil)

        let spmOnlyDir = base.appendingPathComponent("SPMOnly", isDirectory: true)
        try FileManager.default.createDirectory(at: spmOnlyDir, withIntermediateDirectories: true)
        try Data("// swift-tools-version: 6.0\n".utf8).write(to: spmOnlyDir.appendingPathComponent("Package.swift"))
        #expect(SwiftPackageInspector.autoDetectPackageDirectory(in: spmOnlyDir.path) == spmOnlyDir.standardizedFileURL.path)

        let mixedDir = base.appendingPathComponent("Mixed", isDirectory: true)
        try FileManager.default.createDirectory(at: mixedDir, withIntermediateDirectories: true)
        try Data("// swift-tools-version: 6.0\n".utf8).write(to: mixedDir.appendingPathComponent("Package.swift"))
        try FileManager.default.createDirectory(
            at: mixedDir.appendingPathComponent("App.xcodeproj", isDirectory: true),
            withIntermediateDirectories: true
        )
        #expect(SwiftPackageInspector.autoDetectPackageDirectory(in: mixedDir.path) == nil)
    }

    @Test("Decodes swift package describe JSON even with leading diagnostic lines")
    func decodesDescribeJSONWithLeadingNoise() throws {
        let raw = """
        warning: some swiftpm note
        {
          "name": "SamplePkg",
          "path": "/tmp/SamplePkg",
          "products": [
            { "name": "SampleLib", "targets": ["SampleLib"] }
          ],
          "targets": [
            {
              "name": "SampleTests",
              "c99name": "SampleTests",
              "type": "test",
              "module_type": "SwiftTarget",
              "path": "Tests/SampleTests",
              "sources": ["SampleTests.swift"]
            }
          ]
        }
        """

        let decoded = try SystemSwiftPackageDescriber.decodeDescription(
            from: Data(raw.utf8),
            packageDirectory: "/tmp/SamplePkg"
        )
        #expect(decoded.name == "SamplePkg")
        #expect(decoded.defaultTestableSchemeName == "SamplePkg")
        #expect(decoded.testTargets.count == 1)
        #expect(decoded.testTargets[0].sources == ["SampleTests.swift"])
    }

    @Test("Resolves Fixtures/SwiftPackage via directory path and Package.swift path and correlates all 12 tests")
    func resolvesStandalonePackageFixture() throws {
        let dirPath = Self.fixturePackageDir.path
        let manifestPath = Self.fixturePackageDir.appendingPathComponent("Package.swift").path

        let resolvedFromDir = try ProjectResolver().resolve(
            container: .package(dirPath),
            scheme: "SwiftPackageFixture"
        )
        let resolvedFromManifest = try ProjectResolver().resolve(
            container: .package(manifestPath),
            scheme: "SwiftPackageFixture"
        )

        #expect(resolvedFromDir == resolvedFromManifest)
        #expect(resolvedFromDir.container == .package(Self.fixturePackageDir.standardizedFileURL.path))
        #expect(resolvedFromDir.diagnostics.isEmpty)
        #expect(resolvedFromDir.testTargets.map(\.name) == ["SwiftPackageFixtureExtraTests", "SwiftPackageFixtureTests"])
        #expect(
            resolvedFromDir.testTargets[0].sourceFiles.map { URL(fileURLWithPath: $0).lastPathComponent }
                == ["ExtraPackageTests.swift"]
        )
        #expect(
            resolvedFromDir.testTargets[1].sourceFiles.map { URL(fileURLWithPath: $0).lastPathComponent }
                == ["PackageRuntimeTests.swift"]
        )

        let inventory = XcodeTestInventory(
            testPlans: ["SwiftPackageFixture"],
            enabledIdentifiers: [
                "SwiftPackageFixtureExtraTests/ExtraPackageTests/extraTargetIOS17()",
                "SwiftPackageFixtureExtraTests/ExtraPackageTests/extraTargetIOS26()",
                "SwiftPackageFixtureExtraTests/ExtraPackageTests/extraTargetIOS27()",
                "SwiftPackageFixtureExtraTests/ExtraPackageTests/extraUnconstrained()",
                "SwiftPackageFixtureTests/NestedPackageSuite/InnerSuite/narrowsToIOS27()",
                "SwiftPackageFixtureTests/NestedPackageSuite/inheritsSuiteRuntime()",
                "SwiftPackageFixtureTests/PackageRuntimeTests/runsOnIOS17()",
                "SwiftPackageFixtureTests/PackageRuntimeTests/runsOnIOS26()",
                "SwiftPackageFixtureTests/PackageRuntimeTests/runsOnIOS27()",
                "SwiftPackageFixtureTests/PackageRuntimeTests/runsOnIOS27_3()",
                "SwiftPackageFixtureTests/PackageRuntimeTests/unconstrainedRunsOnDefaultRuntime()",
                "SwiftPackageFixtureTests/packageFreeFunctionOnIOS27()",
            ]
        )

        let report = try DiscoveryService().discoverValidated(
            container: .package(dirPath),
            scheme: "SwiftPackageFixture",
            inventory: inventory
        )

        #expect(report.validationMode == .validated)
        #expect(report.diagnostics.isEmpty)
        #expect(report.tests.count == 12)

        let byID = Dictionary(uniqueKeysWithValues: report.tests.map { ($0.identifier, $0) })
        #expect(byID["SwiftPackageFixtureTests/PackageRuntimeTests/unconstrainedRunsOnDefaultRuntime()"]?.effectiveConstraint == nil)
        #expect(byID["SwiftPackageFixtureTests/PackageRuntimeTests/runsOnIOS17()"]?.effectiveConstraint == RuntimeConstraint(.iOS(17)))
        #expect(byID["SwiftPackageFixtureTests/PackageRuntimeTests/runsOnIOS26()"]?.effectiveConstraint == RuntimeConstraint(.iOS(26)))
        #expect(byID["SwiftPackageFixtureTests/PackageRuntimeTests/runsOnIOS27_3()"]?.effectiveConstraint == RuntimeConstraint(.iOS(27, 3)))
        #expect(
            byID["SwiftPackageFixtureTests/NestedPackageSuite/inheritsSuiteRuntime()"]?.effectiveConstraint
                == RuntimeConstraint(.iOS(17), .iOS(26), .iOS(27))
        )
        #expect(byID["SwiftPackageFixtureTests/NestedPackageSuite/InnerSuite/narrowsToIOS27()"]?.effectiveConstraint == RuntimeConstraint(.iOS(27)))
        #expect(byID["SwiftPackageFixtureExtraTests/ExtraPackageTests/extraTargetIOS17()"]?.effectiveConstraint == RuntimeConstraint(.iOS(17)))
        #expect(byID["SwiftPackageFixtureExtraTests/ExtraPackageTests/extraTargetIOS26()"]?.effectiveConstraint == RuntimeConstraint(.iOS(26)))
    }

    @Test("Respects custom path, exclude rules, and multi-product <Name>-Package scheme")
    func respectsCustomPathsExcludesAndMultiProductScheme() throws {
        let pkgDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-spm-custom-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: pkgDir) }

        try FileManager.default.createDirectory(
            at: pkgDir.appendingPathComponent("Sources/Alpha"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: pkgDir.appendingPathComponent("Sources/Beta"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: pkgDir.appendingPathComponent("CustomTests/Excluded"),
            withIntermediateDirectories: true
        )

        let manifest = """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(
            name: "MultiSample",
            products: [
                .library(name: "Alpha", targets: ["Alpha"]),
                .library(name: "Beta", targets: ["Beta"]),
            ],
            targets: [
                .target(name: "Alpha"),
                .target(name: "Beta"),
                .testTarget(
                    name: "CustomAlphaTests",
                    dependencies: ["Alpha"],
                    path: "CustomTests",
                    exclude: ["Excluded"]
                ),
            ]
        )
        """
        try Data(manifest.utf8).write(to: pkgDir.appendingPathComponent("Package.swift"))
        try Data("public let alpha = 1\n".utf8).write(to: pkgDir.appendingPathComponent("Sources/Alpha/Alpha.swift"))
        try Data("public let beta = 2\n".utf8).write(to: pkgDir.appendingPathComponent("Sources/Beta/Beta.swift"))
        try Data("import Testing\n@Test func included() {}\n".utf8).write(
            to: pkgDir.appendingPathComponent("CustomTests/IncludedTests.swift")
        )
        try Data("import Testing\n@Test func shouldBeExcluded() {}\n".utf8).write(
            to: pkgDir.appendingPathComponent("CustomTests/Excluded/ExcludedTests.swift")
        )

        let resolver = ProjectResolver()
        let resolved = try resolver.resolve(container: .package(pkgDir.path), scheme: "MultiSample-Package")
        #expect(resolved.diagnostics.isEmpty)
        #expect(resolved.testTargets.count == 1)
        #expect(resolved.testTargets[0].name == "CustomAlphaTests")
        #expect(resolved.testTargets[0].sourceFiles.map { URL(fileURLWithPath: $0).lastPathComponent } == ["IncludedTests.swift"])

        // Multi-product library scheme 'Alpha' is not configured for testing without a custom .xcscheme.
        #expect {
            try resolver.resolve(container: .package(pkgDir.path), scheme: "Alpha")
        } throws: { error in
            if case let DiscoveryError.schemeNotFound(scheme, searched) = error {
                return scheme == "Alpha" && searched.contains { $0.contains("MultiSample-Package") }
            }
            return false
        }
    }

    @Test("Resolves custom shared .swiftpm/xcode scheme and .xctestplan targets")
    func resolvesCustomSharedSchemeAndTestPlan() throws {
        let pkgDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-spm-scheme-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: pkgDir) }

        let targetADir = pkgDir.appendingPathComponent("Tests/TargetATests", isDirectory: true)
        let targetBDir = pkgDir.appendingPathComponent("Tests/TargetBTests", isDirectory: true)
        let schemesDir = pkgDir.appendingPathComponent(".swiftpm/xcode/xcshareddata/xcschemes", isDirectory: true)
        try FileManager.default.createDirectory(at: targetADir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetBDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: schemesDir, withIntermediateDirectories: true)

        try Data("// swift-tools-version: 6.0\n".utf8).write(to: pkgDir.appendingPathComponent("Package.swift"))
        try Data("import Testing\n@Test func a() {}\n".utf8).write(to: targetADir.appendingPathComponent("ATests.swift"))
        try Data("import Testing\n@Test func b() {}\n".utf8).write(to: targetBDir.appendingPathComponent("BTests.swift"))

        let customSchemeXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Scheme LastUpgradeVersion="1600" version="1.7">
           <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES">
              <Testables>
                 <TestableReference skipped="NO">
                    <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="TargetATests" BlueprintName="TargetATests" BuildableName="TargetATests" ReferencedContainer="container:">
                    </BuildableReference>
                 </TestableReference>
                 <TestableReference skipped="YES">
                    <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="TargetBTests" BlueprintName="TargetBTests" BuildableName="TargetBTests" ReferencedContainer="container:">
                    </BuildableReference>
                 </TestableReference>
              </Testables>
           </TestAction>
        </Scheme>
        """
        try Data(customSchemeXML.utf8).write(to: schemesDir.appendingPathComponent("OnlyA.xcscheme"))

        let testPlanJSON = """
        {
          "testTargets": [
            {
              "enabled": true,
              "target": {
                "containerPath": "container:",
                "identifier": "TargetBTests",
                "name": "TargetBTests"
              }
            }
          ]
        }
        """
        try Data(testPlanJSON.utf8).write(to: pkgDir.appendingPathComponent("OnlyB.xctestplan"))

        let planSchemeXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Scheme LastUpgradeVersion="1600" version="1.7">
           <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES">
              <TestPlans>
                 <TestPlanReference reference="container:OnlyB.xctestplan" default="YES">
                 </TestPlanReference>
              </TestPlans>
           </TestAction>
        </Scheme>
        """
        try Data(planSchemeXML.utf8).write(to: schemesDir.appendingPathComponent("PlanB.xcscheme"))

        let mockDescription = SwiftPackageDescription(
            name: "CustomSchemePkg",
            path: pkgDir.standardizedFileURL.path,
            products: [SwiftPackageProduct(name: "Lib", targets: ["Lib"])],
            targets: [
                SwiftPackageTarget(name: "TargetATests", type: "test", path: "Tests/TargetATests", sources: ["ATests.swift"]),
                SwiftPackageTarget(name: "TargetBTests", type: "test", path: "Tests/TargetBTests", sources: ["BTests.swift"]),
            ]
        )
        let inspector = SwiftPackageInspector(describer: StaticSwiftPackageDescriber(description: mockDescription))
        let resolver = ProjectResolver(packageInspector: inspector)

        let resolvedOnlyA = try resolver.resolve(container: .package(pkgDir.path), scheme: "OnlyA")
        #expect(resolvedOnlyA.diagnostics.isEmpty)
        #expect(resolvedOnlyA.testTargets.map(\.name) == ["TargetATests"])

        let resolvedPlanB = try resolver.resolve(container: .package(pkgDir.path), scheme: "PlanB")
        #expect(resolvedPlanB.diagnostics.isEmpty)
        #expect(resolvedPlanB.testTargets.map(\.name) == ["TargetBTests"])
    }

    @Test("Throws descriptive errors for missing package, invalid manifest, and package without test targets")
    func errorHandlingForInvalidPackages() throws {
        let resolver = ProjectResolver()

        #expect {
            try resolver.resolve(container: .package("/nonexistent/MissingPackage"), scheme: "MissingPackage")
        } throws: { error in
            if case DiscoveryError.containerNotFound = error {
                return true
            }
            return false
        }

        let badPkg = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-spm-invalid-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: badPkg, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: badPkg) }
        try Data("this is not valid swift manifest syntax {{{".utf8).write(
            to: badPkg.appendingPathComponent("Package.swift")
        )

        #expect {
            try resolver.resolve(container: .package(badPkg.path), scheme: "BadPkg")
        } throws: { error in
            if case DiscoveryError.packageInspectionFailed = error {
                return true
            }
            return false
        }

        let noTestsPkg = FileManager.default.temporaryDirectory
            .appendingPathComponent("simphony-spm-notests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: noTestsPkg, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: noTestsPkg) }
        try Data("// swift-tools-version: 6.0\n".utf8).write(to: noTestsPkg.appendingPathComponent("Package.swift"))

        let emptyDescription = SwiftPackageDescription(
            name: "NoTestsPkg",
            path: noTestsPkg.path,
            products: [SwiftPackageProduct(name: "NoTestsLib", targets: ["NoTestsLib"])],
            targets: [SwiftPackageTarget(name: "NoTestsLib", type: "library", path: "Sources/NoTestsLib", sources: [])]
        )
        let mockResolver = ProjectResolver(
            packageInspector: SwiftPackageInspector(
                describer: StaticSwiftPackageDescriber(description: emptyDescription)
            )
        )

        #expect {
            try mockResolver.resolve(container: .package(noTestsPkg.path), scheme: "NoTestsPkg")
        } throws: { error in
            if case let DiscoveryError.noTestTargetsFound(scheme) = error {
                return scheme == "NoTestsPkg"
            }
            return false
        }
    }
}
