import SimphonyModel

public struct InstalledRuntime: Sendable, Hashable, Codable {
    public let identifier: String
    public let platform: RuntimePlatform
    public let version: OSVersion
    public let buildVersion: String?
    public let name: String
    public let isAvailable: Bool

    public init(
        identifier: String,
        platform: RuntimePlatform,
        version: OSVersion,
        buildVersion: String? = nil,
        name: String,
        isAvailable: Bool
    ) {
        self.identifier = identifier
        self.platform = platform
        self.version = version
        self.buildVersion = buildVersion
        self.name = name
        self.isAvailable = isAvailable
    }
}

public struct InstalledDevice: Sendable, Hashable, Codable {
    public let udid: String
    public let name: String
    public let deviceTypeIdentifier: String?
    public let runtimeIdentifier: String
    public let state: String
    public let isAvailable: Bool

    public init(
        udid: String,
        name: String,
        deviceTypeIdentifier: String?,
        runtimeIdentifier: String,
        state: String,
        isAvailable: Bool
    ) {
        self.udid = udid
        self.name = name
        self.deviceTypeIdentifier = deviceTypeIdentifier
        self.runtimeIdentifier = runtimeIdentifier
        self.state = state
        self.isAvailable = isAvailable
    }
}

public struct InstalledDeviceType: Sendable, Hashable, Codable {
    public let identifier: String
    public let name: String
    public let productFamily: String?

    public init(identifier: String, name: String, productFamily: String?) {
        self.identifier = identifier
        self.name = name
        self.productFamily = productFamily
    }
}

public struct SimulatorCatalog: Sendable, Hashable, Codable {
    public let runtimes: [InstalledRuntime]
    public let devices: [InstalledDevice]
    public let deviceTypes: [InstalledDeviceType]

    public init(
        runtimes: [InstalledRuntime],
        devices: [InstalledDevice],
        deviceTypes: [InstalledDeviceType]
    ) {
        self.runtimes = runtimes
        self.devices = devices
        self.deviceTypes = deviceTypes
    }
}

public struct SelectedSimulator: Sendable, Hashable, Codable {
    public let runtime: InstalledRuntime
    public let device: InstalledDevice

    public init(runtime: InstalledRuntime, device: InstalledDevice) {
        self.runtime = runtime
        self.device = device
    }
}
