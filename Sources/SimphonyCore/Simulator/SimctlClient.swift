import Foundation
import SimphonyModel

public enum SimctlError: Error, Sendable, Equatable, CustomStringConvertible {
    case commandFailed(String)
    case decodingFailed(subcommand: String, reason: String)

    public var description: String {
        switch self {
        case let .commandFailed(message):
            "simctl failed: \(message)"
        case let .decodingFailed(subcommand, reason):
            "Failed to decode 'simctl list \(subcommand) --json': \(reason)"
        }
    }
}

public protocol SimulatorCatalogProviding: Sendable {
    func loadCatalog() async throws -> SimulatorCatalog
}

public struct SimctlClient: SimulatorCatalogProviding {
    private let processRunner: any ProcessRunning
    private let xcrunPath: String

    public init(
        processRunner: any ProcessRunning = SystemProcessRunner(),
        xcrunPath: String = "/usr/bin/xcrun"
    ) {
        self.processRunner = processRunner
        self.xcrunPath = xcrunPath
    }

    public func loadCatalog() async throws -> SimulatorCatalog {
        async let runtimesData = runSimctlList("runtimes")
        async let devicesData = runSimctlList("devices")
        async let deviceTypesData = runSimctlList("devicetypes")

        let (rData, dData, dtData) = try await (runtimesData, devicesData, deviceTypesData)

        return try SimulatorCatalog(
            runtimes: parseRuntimes(data: rData),
            devices: parseDevices(data: dData),
            deviceTypes: parseDeviceTypes(data: dtData)
        )
    }

    private func runSimctlList(_ category: String) async throws -> Data {
        let output = try await processRunner.run(
            executable: xcrunPath,
            arguments: ["simctl", "list", category, "--json"]
        )
        guard output.exitCode == 0 else {
            throw SimctlError.commandFailed(
                output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return output.stdout
    }

    // MARK: - JSON Parsing

    private struct RawRuntimesResponse: Decodable {
        struct Entry: Decodable {
            let identifier: String
            let platform: String?
            let version: String
            let buildversion: String?
            let name: String
            let isAvailable: Bool?
        }

        let runtimes: [Entry]
    }

    private struct RawDevicesResponse: Decodable {
        struct Entry: Decodable {
            let udid: String
            let name: String
            let deviceTypeIdentifier: String?
            let state: String?
            let isAvailable: Bool?
        }

        let devices: [String: [Entry]]
    }

    private struct RawDeviceTypesResponse: Decodable {
        struct Entry: Decodable {
            let identifier: String
            let name: String
            let productFamily: String?
        }

        let devicetypes: [Entry]
    }

    public func parseRuntimes(data: Data) throws -> [InstalledRuntime] {
        let decoded: RawRuntimesResponse
        do {
            decoded = try JSONDecoder().decode(RawRuntimesResponse.self, from: data)
        } catch {
            throw SimctlError.decodingFailed(subcommand: "runtimes", reason: error.localizedDescription)
        }

        var results: [InstalledRuntime] = []
        for entry in decoded.runtimes {
            guard isIOSRuntime(platform: entry.platform, identifier: entry.identifier, name: entry.name),
                  let parsedVersion = parseOSVersion(entry.version)
            else {
                continue
            }
            results.append(
                InstalledRuntime(
                    identifier: entry.identifier,
                    platform: .iOS,
                    version: parsedVersion,
                    buildVersion: entry.buildversion,
                    name: entry.name,
                    isAvailable: entry.isAvailable ?? false
                )
            )
        }

        return results.sorted {
            if $0.version != $1.version {
                return $0.version < $1.version
            }
            return $0.identifier < $1.identifier
        }
    }

    public func parseDevices(data: Data) throws -> [InstalledDevice] {
        let decoded: RawDevicesResponse
        do {
            decoded = try JSONDecoder().decode(RawDevicesResponse.self, from: data)
        } catch {
            throw SimctlError.decodingFailed(subcommand: "devices", reason: error.localizedDescription)
        }

        var results: [InstalledDevice] = []
        for (runtimeIdentifier, entries) in decoded.devices {
            for entry in entries {
                results.append(
                    InstalledDevice(
                        udid: entry.udid,
                        name: entry.name,
                        deviceTypeIdentifier: entry.deviceTypeIdentifier,
                        runtimeIdentifier: runtimeIdentifier,
                        state: entry.state ?? "Unknown",
                        isAvailable: entry.isAvailable ?? false
                    )
                )
            }
        }

        return results.sorted {
            if $0.runtimeIdentifier != $1.runtimeIdentifier {
                return $0.runtimeIdentifier < $1.runtimeIdentifier
            }
            if $0.name != $1.name {
                return $0.name < $1.name
            }
            return $0.udid < $1.udid
        }
    }

    public func parseDeviceTypes(data: Data) throws -> [InstalledDeviceType] {
        let decoded: RawDeviceTypesResponse
        do {
            decoded = try JSONDecoder().decode(RawDeviceTypesResponse.self, from: data)
        } catch {
            throw SimctlError.decodingFailed(subcommand: "devicetypes", reason: error.localizedDescription)
        }

        return decoded.devicetypes.map {
            InstalledDeviceType(
                identifier: $0.identifier,
                name: $0.name,
                productFamily: $0.productFamily
            )
        }.sorted { $0.identifier < $1.identifier }
    }

    private func isIOSRuntime(platform: String?, identifier: String, name: String) -> Bool {
        if let platform {
            return platform.caseInsensitiveCompare("iOS") == .orderedSame
        }
        return identifier.contains(".SimRuntime.iOS-") || name.hasPrefix("iOS ")
    }

    private func parseOSVersion(_ raw: String) -> OSVersion? {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard (1 ... 3).contains(parts.count) else {
            return nil
        }
        var numbers: [Int] = []
        for part in parts {
            guard let value = Int(part), value >= 0 else {
                return nil
            }
            numbers.append(value)
        }
        switch numbers.count {
        case 1:
            return OSVersion(major: numbers[0], minor: 0, patch: 0)
        case 2:
            return OSVersion(major: numbers[0], minor: numbers[1], patch: 0)
        case 3:
            return OSVersion(major: numbers[0], minor: numbers[1], patch: numbers[2])
        default:
            return nil
        }
    }
}
