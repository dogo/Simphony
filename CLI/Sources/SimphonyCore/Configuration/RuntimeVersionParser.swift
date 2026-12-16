import Foundation
import SimphonyModel

public enum RuntimeVersionParser {
    public static func parse(_ raw: String) throws -> RuntimeVersion {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ConfigurationError.invalidRuntimeVersion(raw)
        }

        var versionPart = trimmed
        let lower = trimmed.lowercased()
        if lower.hasPrefix("ios ") {
            versionPart = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces)
        } else if lower.hasPrefix("ios-") {
            versionPart = String(trimmed.dropFirst(4))
        } else if lower.hasPrefix("ios") {
            let remainder = String(trimmed.dropFirst(3))
            if remainder.first?.isNumber == true {
                versionPart = remainder
            }
        }

        let parts = versionPart.split(separator: ".", omittingEmptySubsequences: false)
        guard (1 ... 3).contains(parts.count) else {
            throw ConfigurationError.invalidRuntimeVersion(raw)
        }

        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy(\.isASCII),
                  part.allSatisfy(\.isNumber),
                  let value = Int(part),
                  value >= 0
            else {
                throw ConfigurationError.invalidRuntimeVersion(raw)
            }
            numbers.append(value)
        }

        switch numbers.count {
        case 1:
            return .iOS(numbers[0])
        case 2:
            return .iOS(numbers[0], numbers[1])
        case 3:
            return .iOS(numbers[0], numbers[1], numbers[2])
        default:
            throw ConfigurationError.invalidRuntimeVersion(raw)
        }
    }
}
