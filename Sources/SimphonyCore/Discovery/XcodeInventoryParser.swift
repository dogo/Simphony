import Foundation

public struct XcodeTestInventory: Sendable, Hashable, Codable {
    public let testPlans: [String]
    public let enabledIdentifiers: [String]
    public let disabledIdentifiers: [String]

    public init(
        testPlans: [String],
        enabledIdentifiers: [String],
        disabledIdentifiers: [String] = []
    ) {
        self.testPlans = testPlans
        self.enabledIdentifiers = enabledIdentifiers
        self.disabledIdentifiers = disabledIdentifiers
    }
}

public struct XcodeInventoryParser: Sendable {
    public init() {}

    private struct RawEnumerationDocument: Decodable {
        struct PlanEntry: Decodable {
            struct TestIdentifierEntry: Decodable {
                let identifier: String
            }

            let testPlan: String?
            let enabledTests: [TestIdentifierEntry]?
            let disabledTests: [TestIdentifierEntry]?
        }

        let errors: [String]?
        let values: [PlanEntry]?
    }

    public func parse(data: Data) throws -> XcodeTestInventory {
        let decoded: RawEnumerationDocument
        do {
            decoded = try JSONDecoder().decode(RawEnumerationDocument.self, from: data)
        } catch {
            throw DiscoveryError.invalidInventoryJSON(error.localizedDescription)
        }

        let errors = decoded.errors ?? []
        if !errors.isEmpty {
            throw DiscoveryError.inventoryContainsErrors(errors)
        }

        let values = decoded.values ?? []
        var testPlans: [String] = []
        var enabledSet: Set<String> = []
        var disabledSet: Set<String> = []

        for entry in values {
            if let plan = entry.testPlan, !testPlans.contains(plan) {
                testPlans.append(plan)
            }
            for test in entry.enabledTests ?? [] {
                enabledSet.insert(test.identifier)
            }
            for test in entry.disabledTests ?? [] {
                disabledSet.insert(test.identifier)
            }
        }

        return XcodeTestInventory(
            testPlans: testPlans,
            enabledIdentifiers: enabledSet.sorted(),
            disabledIdentifiers: disabledSet.sorted()
        )
    }

    public func parse(filePath: String) throws -> XcodeTestInventory {
        let data = try Data(contentsOf: URL(fileURLWithPath: filePath))
        return try parse(data: data)
    }
}
