public struct Greeting: Sendable {
    public init() {}

    public func message(for name: String) -> String {
        "Hello, \(name)"
    }
}
