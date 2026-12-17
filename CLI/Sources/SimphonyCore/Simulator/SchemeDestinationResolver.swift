import Foundation

public struct SchemeDestinationEligibility: Sendable, Hashable {
    public let compatibleSimulatorUDIDs: Set<String>
    public let incompatibleReasonsByUDID: [String: String]

    public init(
        compatibleSimulatorUDIDs: Set<String>,
        incompatibleReasonsByUDID: [String: String] = [:]
    ) {
        self.compatibleSimulatorUDIDs = compatibleSimulatorUDIDs
        self.incompatibleReasonsByUDID = incompatibleReasonsByUDID
    }
}

public protocol SchemeDestinationProviding: Sendable {
    func eligibleDestinations(
        container: ProjectContainer,
        scheme: String,
        configuration: String
    ) async throws -> SchemeDestinationEligibility?
}

public struct SchemeDestinationResolver: SchemeDestinationProviding {
    private let processRunner: any ProcessRunning
    private let xcodebuildPath: String

    public init(
        processRunner: any ProcessRunning = SystemProcessRunner(),
        xcodebuildPath: String = "/usr/bin/xcodebuild"
    ) {
        self.processRunner = processRunner
        self.xcodebuildPath = xcodebuildPath
    }

    public func eligibleDestinations(
        container: ProjectContainer,
        scheme: String,
        configuration: String
    ) async throws -> SchemeDestinationEligibility? {
        let args = ["-showdestinations"]
            + XcodebuildCommandBuilder.containerArguments(for: container)
            + ["-scheme", scheme, "-configuration", configuration]

        let output = try await processRunner.run(executable: xcodebuildPath, arguments: args)
        guard output.exitCode == 0 else {
            return nil
        }

        let parsed = parse(output: output.stdoutString + "\n" + output.stderrString)
        if parsed.compatibleSimulatorUDIDs.isEmpty, parsed.incompatibleReasonsByUDID.isEmpty {
            return nil
        }
        return parsed
    }

    public func parse(output: String) -> SchemeDestinationEligibility {
        enum Section {
            case none
            case compatible
            case incompatible
        }

        var section: Section = .none
        var compatibleUDIDs: Set<String> = []
        var incompatibleReasons: [String: String] = [:]

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Destinations compatible with") {
                section = .compatible
                continue
            }
            if line.hasPrefix("Destinations incompatible with") {
                section = .incompatible
                continue
            }

            guard section != .none,
                  line.hasPrefix("{"),
                  line.hasSuffix("}")
            else {
                continue
            }

            let fields = parseBracedFields(line)
            guard fields["platform"] == "iOS Simulator",
                  let id = fields["id"],
                  !id.isEmpty,
                  !id.localizedCaseInsensitiveContains("placeholder")
            else {
                continue
            }

            switch section {
            case .compatible:
                compatibleUDIDs.insert(id)
            case .incompatible:
                incompatibleReasons[id] = fields["error"] ?? "Destination is incompatible with scheme."
            case .none:
                break
            }
        }

        return SchemeDestinationEligibility(
            compatibleSimulatorUDIDs: compatibleUDIDs,
            incompatibleReasonsByUDID: incompatibleReasons
        )
    }

    private func parseBracedFields(_ line: String) -> [String: String] {
        let inner = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
        var fields: [String: String] = [:]

        // `error:` is always the last field when present and may contain commas.
        let mainPart: Substring
        if let errorRange = inner.range(of: ", error:") {
            mainPart = inner[..<errorRange.lowerBound]
            fields["error"] = inner[errorRange.upperBound...].trimmingCharacters(in: .whitespaces)
        } else {
            mainPart = inner[...]
        }

        for pair in mainPart.split(separator: ",") {
            let parts = pair.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            fields[key] = value
        }

        return fields
    }
}
