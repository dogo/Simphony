public enum SimphonyExitCode: Int32, Sendable, Hashable, CaseIterable, CustomStringConvertible {
    case success = 0
    case testFailure = 1
    case invalidConfiguration = 2
    case runtimeUnavailable = 3
    case buildFailure = 4
    case executionFailure = 5
    case discoveryFailure = 6
    case reportingFailure = 7
    case incompleteCoverage = 8
    case interrupted = 130

    /// Deterministic precedence order from highest to lowest:
    /// `130 > 2 > 6 > 3 > 4 > 5 > 7 > 1 > 8 > 0`
    public static let precedenceOrder: [SimphonyExitCode] = [
        .interrupted,
        .invalidConfiguration,
        .discoveryFailure,
        .runtimeUnavailable,
        .buildFailure,
        .executionFailure,
        .reportingFailure,
        .testFailure,
        .incompleteCoverage,
        .success,
    ]

    public static func resolve(_ observed: [SimphonyExitCode]) -> SimphonyExitCode {
        let set = Set(observed)
        for code in precedenceOrder where set.contains(code) {
            return code
        }
        return .success
    }

    public var description: String {
        switch self {
        case .success: "0 (Success)"
        case .testFailure: "1 (Test failure)"
        case .invalidConfiguration: "2 (Invalid configuration or arguments)"
        case .runtimeUnavailable: "3 (Runtime or simulator unavailable)"
        case .buildFailure: "4 (Build failure)"
        case .executionFailure: "5 (Infrastructure or execution failure)"
        case .discoveryFailure: "6 (Discovery or planning failure)"
        case .reportingFailure: "7 (Reporting failure)"
        case .incompleteCoverage: "8 (Incomplete coverage due to missing runtime)"
        case .interrupted: "130 (Interrupted by user)"
        }
    }
}
