import Foundation
import SimphonyCore
import SimphonyModel
import Testing

private struct MockProcessRunner: ProcessRunning {
    let responses: [String: Data]

    func run(
        executable: String,
        arguments: [String],
        environment: [String: String]?,
        currentDirectory: String?
    ) async throws -> ProcessOutput {
        let key = arguments.joined(separator: " ")
        guard let data = responses[key] else {
            return ProcessOutput(exitCode: 1, stdout: Data(), stderr: Data("unexpected args: \(key)".utf8))
        }
        return ProcessOutput(exitCode: 0, stdout: data, stderr: Data())
    }
}

@Suite("SimctlClient & SimulatorSelector")
struct SimctlAndSelectorTests {
    private let runtimesJSON = """
    {
      "runtimes": [
        {
          "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-18-0",
          "platform": "iOS",
          "version": "18.0",
          "buildversion": "22A1",
          "name": "iOS 18.0",
          "isAvailable": true
        },
        {
          "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-18-5",
          "platform": "iOS",
          "version": "18.5",
          "buildversion": "22F1",
          "name": "iOS 18.5",
          "isAvailable": true
        },
        {
          "identifier": "com.apple.CoreSimulator.SimRuntime.tvOS-18-5",
          "platform": "tvOS",
          "version": "18.5",
          "name": "tvOS 18.5",
          "isAvailable": true
        },
        {
          "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-26-2",
          "platform": "iOS",
          "version": "26.2",
          "buildversion": "23C1",
          "name": "iOS 26.2",
          "isAvailable": true
        }
      ]
    }
    """

    private let devicesJSON = """
    {
      "devices": {
        "com.apple.CoreSimulator.SimRuntime.iOS-18-0": [
          {
            "udid": "UDID-180-IPHONE15",
            "name": "iPhone 15",
            "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-15",
            "state": "Shutdown",
            "isAvailable": true
          }
        ],
        "com.apple.CoreSimulator.SimRuntime.iOS-18-5": [
          {
            "udid": "UDID-185-IPAD",
            "name": "iPad Pro",
            "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPad-Pro",
            "state": "Shutdown",
            "isAvailable": true
          },
          {
            "udid": "UDID-185-IPHONE16",
            "name": "iPhone 16",
            "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-16",
            "state": "Shutdown",
            "isAvailable": true
          },
          {
            "udid": "UDID-185-IPHONE15",
            "name": "iPhone 15",
            "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-15",
            "state": "Shutdown",
            "isAvailable": true
          }
        ],
        "com.apple.CoreSimulator.SimRuntime.iOS-26-2": [
          {
            "udid": "UDID-262-IPHONE17",
            "name": "iPhone 17",
            "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
            "state": "Shutdown",
            "isAvailable": true
          }
        ]
      }
    }
    """

    private let deviceTypesJSON = """
    {
      "devicetypes": [
        { "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-15", "name": "iPhone 15", "productFamily": "iPhone" },
        { "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-16", "name": "iPhone 16", "productFamily": "iPhone" },
        { "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17", "name": "iPhone 17", "productFamily": "iPhone" },
        { "identifier": "com.apple.CoreSimulator.SimDeviceType.iPad-Pro", "name": "iPad Pro", "productFamily": "iPad" }
      ]
    }
    """

    @Test("Loads and parses simctl JSON catalog filtering to iOS runtimes")
    func loadsCatalogViaMockRunner() async throws {
        let mock = MockProcessRunner(responses: [
            "simctl list runtimes --json": Data(runtimesJSON.utf8),
            "simctl list devices --json": Data(devicesJSON.utf8),
            "simctl list devicetypes --json": Data(deviceTypesJSON.utf8),
        ])

        let catalog = try await SimctlClient(processRunner: mock).loadCatalog()
        #expect(catalog.runtimes.map(\.version) == [
            OSVersion(major: 18, minor: 0, patch: 0),
            OSVersion(major: 18, minor: 5, patch: 0),
            OSVersion(major: 26, minor: 2, patch: 0),
        ])
        #expect(catalog.devices.count == 5)
        #expect(catalog.deviceTypes.count == 4)
    }

    @Test("Selects latest-patch runtime and follows deterministic device preference order")
    func deterministicSelectionOrder() async throws {
        let mock = MockProcessRunner(responses: [
            "simctl list runtimes --json": Data(runtimesJSON.utf8),
            "simctl list devices --json": Data(devicesJSON.utf8),
            "simctl list devicetypes --json": Data(deviceTypesJSON.utf8),
        ])
        let catalog = try await SimctlClient(processRunner: mock).loadCatalog()
        let selector = SimulatorSelector()

        // 1. latest-patch picks 18.5 over 18.0; default deterministic iPhone skips iPad Pro and picks iPhone 15 (alphabetical before iPhone 16).
        let fallback = try #require(selector.select(for: .iOS(18), in: catalog))
        #expect(fallback.runtime.version == OSVersion(major: 18, minor: 5, patch: 0))
        #expect(fallback.device.udid == "UDID-185-IPHONE15")

        // 2. preferredDevices overrides alphabetical fallback.
        let preferred = try #require(
            selector.select(for: .iOS(18), in: catalog, preferredDevices: ["iPhone 17", "iPhone 16"])
        )
        #expect(preferred.device.udid == "UDID-185-IPHONE16")

        // 3. requestedDevice takes highest precedence over preferredDevices.
        let requested = try #require(
            selector.select(
                for: .iOS(18),
                in: catalog,
                requestedDevice: "iPhone 15",
                preferredDevices: ["iPhone 16"]
            )
        )
        #expect(requested.device.udid == "UDID-185-IPHONE15")
    }

    @Test("Parses xcodebuild -showdestinations output for compatible and incompatible iOS Simulators")
    func parsesShowDestinationsOutput() {
        let output = """
        Available destinations for the "AppTests" scheme:
        Destinations compatible with the "AppTests" scheme:
                { platform:iOS, id:dvtdevice-DVTiPhonePlaceholder-iphoneos:placeholder, name:Any iOS Device }
                { platform:iOS Simulator, id:dvtdevice-DVTiOSDeviceSimulatorPlaceholder-iphonesimulator:placeholder, name:Any iOS Simulator Device }
                { platform:iOS Simulator, arch:arm64, id:UDID-262-IPHONE17, OS:26.2, name:iPhone 17 }
                { platform:iOS Simulator, arch:arm64, id:UDID-185-IPAD, OS:18.5, name:iPad Pro }
                { platform:macOS, arch:arm64, variant:Designed for [iPad,iPhone], id:MAC-1, name:My Mac }
        Destinations incompatible with the "AppTests" scheme:
                { platform:iOS Simulator, arch:arm64, id:UDID-180-IPHONE15, OS:18.0, name:iPhone 15, error:iOS 18.0 is below deployment target, requires 18.5 }
        """

        let parsed = SchemeDestinationResolver().parse(output: output)
        #expect(parsed.compatibleSimulatorUDIDs == ["UDID-262-IPHONE17", "UDID-185-IPAD"])
        #expect(
            parsed.incompatibleReasonsByUDID == [
                "UDID-180-IPHONE15": "iOS 18.0 is below deployment target, requires 18.5",
            ]
        )
    }

    @Test("Filters simulators by scheme eligibility and supports iPad-only fallback")
    func filtersBySchemeEligibilityAndSupportsIPadOnlyFallback() async throws {
        let mock = MockProcessRunner(responses: [
            "simctl list runtimes --json": Data(runtimesJSON.utf8),
            "simctl list devices --json": Data(devicesJSON.utf8),
            "simctl list devicetypes --json": Data(deviceTypesJSON.utf8),
        ])
        let catalog = try await SimctlClient(processRunner: mock).loadCatalog()
        let selector = SimulatorSelector()

        // Deployment target higher than iOS 18 -> only iOS 26.2 simulator is eligible.
        let highTargetEligible: Set = ["UDID-262-IPHONE17"]
        #expect(selector.select(for: .iOS(18), in: catalog, eligibleDeviceUDIDs: highTargetEligible) == nil)
        let latestHigh = try #require(
            selector.selectLatestAvailable(in: catalog, eligibleDeviceUDIDs: highTargetEligible)
        )
        #expect(latestHigh.device.udid == "UDID-262-IPHONE17")

        // iPad-only app -> only iPad Pro is eligible; selector falls back deterministically to the eligible iPad.
        let iPadOnlyEligible: Set = ["UDID-185-IPAD"]
        let selectedIPad = try #require(
            selector.select(for: .iOS(18), in: catalog, eligibleDeviceUDIDs: iPadOnlyEligible)
        )
        #expect(selectedIPad.device.udid == "UDID-185-IPAD")
        #expect(selectedIPad.device.name == "iPad Pro")
    }

    @Test("Parses Available/Ineligible destination headers and preserves empty eligible sets without silent fallback")
    func parsesAvailableAndIneligibleHeadersAndDistinguishesUnrecognizedOutput() async throws {
        let availableIneligibleOutput = """
        Available destinations for the "App" scheme:
                { platform:iOS Simulator, id:dvtdevice-DVTiOSDeviceSimulatorPlaceholder-iphonesimulator:placeholder, name:Any iOS Simulator Device }
                { platform:iOS Simulator, arch:arm64, id:UDID-262-IPHONE17, OS:26.2, name:iPhone 17 }
        Ineligible destinations for the "App" scheme:
                { platform:iOS Simulator, arch:arm64, id:UDID-180-IPHONE15, OS:18.0, name:iPhone 15, error:iOS 18.0 is below deployment target }
        """

        let parsed = SchemeDestinationResolver().parse(output: availableIneligibleOutput)
        #expect(parsed.recognizedHeaders)
        #expect(parsed.compatibleSimulatorUDIDs == ["UDID-262-IPHONE17"])
        #expect(parsed.incompatibleReasonsByUDID == ["UDID-180-IPHONE15": "iOS 18.0 is below deployment target"])

        // Recognized headers with ZERO eligible iOS Simulators (e.g. macOS-only scheme) MUST return non-nil empty set.
        let macOnlyOutput = """
        Available destinations for the "MacTool" scheme:
                { platform:macOS, arch:arm64, id:MAC-1, name:My Mac }
        """
        let macOnlyMock = MockProcessRunner(responses: [
            "-showdestinations -project App.xcodeproj -scheme MacTool -configuration Debug": Data(macOnlyOutput.utf8),
        ])
        let macEligibility = try await SchemeDestinationResolver(processRunner: macOnlyMock).eligibleDestinations(
            container: .project("App.xcodeproj"),
            scheme: "MacTool",
            configuration: "Debug"
        )
        let unwrappedMac = try #require(macEligibility)
        #expect(unwrappedMac.recognizedHeaders)
        #expect(unwrappedMac.compatibleSimulatorUDIDs.isEmpty)

        // Unrecognized output format returns nil so caller surfaces an explicit fallback warning.
        let garbageMock = MockProcessRunner(responses: [
            "-showdestinations -project App.xcodeproj -scheme Unknown -configuration Debug": Data("unexpected output\n".utf8),
        ])
        let garbageResult = try await SchemeDestinationResolver(processRunner: garbageMock).eligibleDestinations(
            container: .project("App.xcodeproj"),
            scheme: "Unknown",
            configuration: "Debug"
        )
        #expect(garbageResult == nil)
    }
}
