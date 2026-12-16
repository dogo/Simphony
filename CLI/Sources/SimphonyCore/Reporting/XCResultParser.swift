import Foundation

public enum TestCaseOutcome: String, Sendable, Hashable, Codable {
    case passed
    case failed
    case skipped
}

public struct XCResultTestCase: Sendable, Hashable, Codable {
    public let canonicalIdentifier: String
    public let targetName: String
    public let displayName: String
    public let outcome: TestCaseOutcome
    public let durationSeconds: Double
    public let messages: [String]

    public init(
        canonicalIdentifier: String,
        targetName: String,
        displayName: String,
        outcome: TestCaseOutcome,
        durationSeconds: Double,
        messages: [String] = []
    ) {
        self.canonicalIdentifier = canonicalIdentifier
        self.targetName = targetName
        self.displayName = displayName
        self.outcome = outcome
        self.durationSeconds = durationSeconds
        self.messages = messages
    }
}

public enum XCResultParserError: Error, Sendable, Equatable, CustomStringConvertible {
    case toolFailed(String)
    case decodingFailed(String)

    public var description: String {
        switch self {
        case let .toolFailed(reason):
            "xcresulttool failed: \(reason)"
        case let .decodingFailed(reason):
            "Failed to decode xcresulttool JSON: \(reason)"
        }
    }
}

public struct XCResultParser: Sendable {
    private let processRunner: any ProcessRunning
    private let xcrunPath: String

    public init(
        processRunner: any ProcessRunning = SystemProcessRunner(),
        xcrunPath: String = "/usr/bin/xcrun"
    ) {
        self.processRunner = processRunner
        self.xcrunPath = xcrunPath
    }

    public func parse(xcresultPath: String) async throws -> [XCResultTestCase] {
        let output = try await processRunner.run(
            executable: xcrunPath,
            arguments: ["xcresulttool", "get", "test-results", "tests", "--path", xcresultPath]
        )
        guard output.exitCode == 0 else {
            throw XCResultParserError.toolFailed(
                output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return try parse(jsonData: output.stdout)
    }

    private struct RawTestsDocument: Decodable {
        let testNodes: [RawTestNode]?
    }

    private struct RawTestNode: Decodable {
        let name: String
        let nodeIdentifier: String?
        let nodeType: String
        let result: String?
        let durationInSeconds: Double?
        let children: [RawTestNode]?
    }

    public func parse(jsonData: Data) throws -> [XCResultTestCase] {
        let decoded: RawTestsDocument
        do {
            decoded = try JSONDecoder().decode(RawTestsDocument.self, from: jsonData)
        } catch {
            throw XCResultParserError.decodingFailed(error.localizedDescription)
        }

        var results: [XCResultTestCase] = []
        for node in decoded.testNodes ?? [] {
            collectTestCases(from: node, currentBundle: nil, into: &results)
        }
        return results.sorted { $0.canonicalIdentifier < $1.canonicalIdentifier }
    }

    private func collectTestCases(
        from node: RawTestNode,
        currentBundle: String?,
        into results: inout [XCResultTestCase]
    ) {
        let bundleName: String? = switch node.nodeType {
        case "Unit test bundle", "UI test bundle":
            node.name
        default:
            currentBundle
        }

        if node.nodeType == "Test Case" {
            let target = bundleName ?? ""
            let nodeID = node.nodeIdentifier ?? node.name
            let canonicalID = target.isEmpty ? nodeID : "\(target)/\(nodeID)"
            let outcome = mapOutcome(node.result)
            let messages = collectDiagnosticMessages(from: node.children ?? [])
            results.append(
                XCResultTestCase(
                    canonicalIdentifier: canonicalID,
                    targetName: target,
                    displayName: node.name,
                    outcome: outcome,
                    durationSeconds: node.durationInSeconds ?? 0,
                    messages: messages
                )
            )
            return
        }

        for child in node.children ?? [] {
            collectTestCases(from: child, currentBundle: bundleName, into: &results)
        }
    }

    private func mapOutcome(_ raw: String?) -> TestCaseOutcome {
        switch raw?.lowercased() {
        case "passed":
            .passed
        case "skipped":
            .skipped
        default:
            .failed
        }
    }

    private func collectDiagnosticMessages(from nodes: [RawTestNode]) -> [String] {
        var messages: [String] = []
        for node in nodes {
            if node.nodeType == "Failure Message" || node.nodeType == "Skip Message" {
                messages.append(node.name)
            } else if let children = node.children {
                messages.append(contentsOf: collectDiagnosticMessages(from: children))
            }
        }
        return messages
    }
}
