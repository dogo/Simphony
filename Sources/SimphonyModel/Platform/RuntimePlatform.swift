public enum RuntimePlatform: String, Sendable, Hashable, Codable, CaseIterable, CustomStringConvertible {
    case iOS

    public var description: String {
        rawValue
    }
}
