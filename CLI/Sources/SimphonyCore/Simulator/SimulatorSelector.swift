import SimphonyModel

public struct SimulatorSelector: Sendable {
    public init() {}

    /// Selects the latest-patch installed available runtime matching `constraint`
    /// that has a compatible available simulator according to deterministic device preference:
    /// 1. `requestedDevice` (exact name)
    /// 2. `preferredDevices` (in configured order)
    /// 3. First compatible iPhone sorted deterministically by name, then UDID
    /// 4. If `eligibleDeviceUDIDs` is provided (scheme-filtered, e.g. iPad-only app) and no eligible iPhones exist,
    ///    falls back to the first deterministic eligible simulator.
    public func select(
        for constraint: RuntimeVersion,
        in catalog: SimulatorCatalog,
        requestedDevice: String? = nil,
        preferredDevices: [String] = [],
        eligibleDeviceUDIDs: Set<String>? = nil
    ) -> SelectedSimulator? {
        let matchingRuntimes = catalog.runtimes
            .filter { $0.isAvailable && constraint.matches(platform: $0.platform, version: $0.version) }
            .sorted { lhs, rhs in
                if lhs.version != rhs.version {
                    return lhs.version > rhs.version
                }
                return lhs.identifier < rhs.identifier
            }

        for runtime in matchingRuntimes {
            if let device = selectDevice(
                for: runtime,
                in: catalog,
                requestedDevice: requestedDevice,
                preferredDevices: preferredDevices,
                eligibleDeviceUDIDs: eligibleDeviceUDIDs
            ) {
                return SelectedSimulator(runtime: runtime, device: device)
            }
        }

        return nil
    }

    /// Selects the latest available iOS runtime with a compatible simulator,
    /// optionally constrained by an allowed runtime list and scheme-eligible simulator UDIDs.
    public func selectLatestAvailable(
        in catalog: SimulatorCatalog,
        allowedRuntimes: [RuntimeVersion]? = nil,
        requestedDevice: String? = nil,
        preferredDevices: [String] = [],
        eligibleDeviceUDIDs: Set<String>? = nil
    ) -> SelectedSimulator? {
        let candidates = catalog.runtimes
            .filter { runtime in
                guard runtime.isAvailable else { return false }
                if let allowedRuntimes {
                    return allowedRuntimes.contains {
                        $0.matches(platform: runtime.platform, version: runtime.version)
                    }
                }
                return true
            }
            .sorted { lhs, rhs in
                if lhs.version != rhs.version {
                    return lhs.version > rhs.version
                }
                return lhs.identifier < rhs.identifier
            }

        for runtime in candidates {
            if let device = selectDevice(
                for: runtime,
                in: catalog,
                requestedDevice: requestedDevice,
                preferredDevices: preferredDevices,
                eligibleDeviceUDIDs: eligibleDeviceUDIDs
            ) {
                return SelectedSimulator(runtime: runtime, device: device)
            }
        }

        return nil
    }

    public func selectDevice(
        for runtime: InstalledRuntime,
        in catalog: SimulatorCatalog,
        requestedDevice: String? = nil,
        preferredDevices: [String] = [],
        eligibleDeviceUDIDs: Set<String>? = nil
    ) -> InstalledDevice? {
        let availableDevices = catalog.devices
            .filter { device in
                guard device.isAvailable, device.runtimeIdentifier == runtime.identifier else {
                    return false
                }
                if let eligibleDeviceUDIDs {
                    return eligibleDeviceUDIDs.contains(device.udid)
                }
                return true
            }
            .sorted { lhs, rhs in
                if lhs.name != rhs.name {
                    return lhs.name < rhs.name
                }
                return lhs.udid < rhs.udid
            }

        guard !availableDevices.isEmpty else {
            return nil
        }

        if let requestedDevice, let exact = availableDevices.first(where: { $0.name == requestedDevice }) {
            return exact
        }

        for preferred in preferredDevices {
            if let exact = availableDevices.first(where: { $0.name == preferred }) {
                return exact
            }
        }

        let deviceTypesByID = Dictionary(
            catalog.deviceTypes.map { ($0.identifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let compatibleIPhones = availableDevices.filter { device in
            if let typeID = device.deviceTypeIdentifier,
               let deviceType = deviceTypesByID[typeID],
               let family = deviceType.productFamily {
                return family.caseInsensitiveCompare("iPhone") == .orderedSame
            }
            return device.name.hasPrefix("iPhone")
        }

        if let iphone = compatibleIPhones.first {
            return iphone
        }

        // For scheme-filtered destinations (e.g. iPad-only apps), allow deterministic fallback to eligible non-iPhone simulators.
        if eligibleDeviceUDIDs != nil {
            return availableDevices.first
        }

        return nil
    }
}
