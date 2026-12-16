import Foundation

public struct RuntimeEnvironment: Sendable, Hashable, Codable, CustomStringConvertible {
    public let platform: RuntimePlatform
    public let version: OSVersion

    public init(platform: RuntimePlatform, version: OSVersion) {
        self.platform = platform
        self.version = version
    }

    public var description: String {
        "\(platform) \(version)"
    }

    public static var current: RuntimeEnvironment? {
        #if os(iOS)
            let osVersion = ProcessInfo.processInfo.operatingSystemVersion
            return RuntimeEnvironment(
                platform: .iOS,
                version: OSVersion(
                    major: osVersion.majorVersion,
                    minor: osVersion.minorVersion,
                    patch: osVersion.patchVersion
                )
            )
        #else
            return nil
        #endif
    }
}
