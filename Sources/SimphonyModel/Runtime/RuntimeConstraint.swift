public struct RuntimeConstraint: Sendable, Hashable, Codable, CustomStringConvertible {
    public let versions: [RuntimeVersion]

    public init(_ versions: [RuntimeVersion]) {
        var deduplicated: [RuntimeVersion] = []
        for version in versions where !deduplicated.contains(version) {
            deduplicated.append(version)
        }
        self.versions = deduplicated
    }

    public init(_ versions: RuntimeVersion...) {
        self.init(versions)
    }

    public var isEmpty: Bool {
        versions.isEmpty
    }

    public func matches(_ environment: RuntimeEnvironment?) -> Bool {
        guard let environment else {
            return false
        }
        return versions.contains { $0.matches(environment) }
    }

    public func intersecting(_ other: RuntimeConstraint) -> RuntimeConstraint {
        var result: [RuntimeVersion] = []
        for lhs in versions {
            for rhs in other.versions {
                if let intersection = lhs.intersection(rhs), !result.contains(intersection) {
                    result.append(intersection)
                }
            }
        }
        return RuntimeConstraint(result)
    }

    public static func intersect(_ constraints: [RuntimeConstraint]) -> RuntimeConstraint? {
        guard var current = constraints.first else {
            return nil
        }
        for next in constraints.dropFirst() {
            current = current.intersecting(next)
        }
        return current
    }

    public static let skipReasonPrefix = "Requires runtime ["

    public func skipReason(for environment: RuntimeEnvironment?) -> String {
        let required = versions.isEmpty
            ? "none (empty intersection)"
            : versions.map(\.description).joined(separator: ", ")
        let actual = environment?.description ?? "unsupported platform"
        return "\(Self.skipReasonPrefix)\(required)] (current: \(actual))"
    }

    public var description: String {
        versions.map(\.description).joined(separator: ", ")
    }
}
