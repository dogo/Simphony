public struct RuntimeVersion: Sendable, Hashable, Codable, CustomStringConvertible {
    public let platform: RuntimePlatform
    public let major: Int
    public let minor: Int?
    public let patch: Int?

    public init(platform: RuntimePlatform, major: Int, minor: Int? = nil, patch: Int? = nil) {
        self.platform = platform
        self.major = major
        self.minor = minor
        self.patch = minor == nil ? nil : patch
    }

    public static func iOS(_ major: Int) -> RuntimeVersion {
        RuntimeVersion(platform: .iOS, major: major)
    }

    public static func iOS(_ major: Int, _ minor: Int) -> RuntimeVersion {
        RuntimeVersion(platform: .iOS, major: major, minor: minor)
    }

    public static func iOS(_ major: Int, _ minor: Int, _ patch: Int) -> RuntimeVersion {
        RuntimeVersion(platform: .iOS, major: major, minor: minor, patch: patch)
    }

    public func matches(platform: RuntimePlatform, version: OSVersion) -> Bool {
        guard self.platform == platform, self.major == version.major else {
            return false
        }
        if let minor, minor != version.minor {
            return false
        }
        if let patch, patch != version.patch {
            return false
        }
        return true
    }

    public func matches(_ environment: RuntimeEnvironment) -> Bool {
        matches(platform: environment.platform, version: environment.version)
    }

    public func intersection(_ other: RuntimeVersion) -> RuntimeVersion? {
        guard platform == other.platform, major == other.major else {
            return nil
        }

        let resolvedMinor: Int?
        switch (minor, other.minor) {
        case let (lhs?, rhs?) where lhs != rhs:
            return nil
        case let (lhs?, _):
            resolvedMinor = lhs
        case let (nil, rhs?):
            resolvedMinor = rhs
        case (nil, nil):
            resolvedMinor = nil
        }

        let resolvedPatch: Int?
        switch (patch, other.patch) {
        case let (lhs?, rhs?) where lhs != rhs:
            return nil
        case let (lhs?, _):
            resolvedPatch = lhs
        case let (nil, rhs?):
            resolvedPatch = rhs
        case (nil, nil):
            resolvedPatch = nil
        }

        return RuntimeVersion(
            platform: platform,
            major: major,
            minor: resolvedMinor,
            patch: resolvedPatch
        )
    }

    public var description: String {
        switch (minor, patch) {
        case (nil, _):
            "\(platform) \(major)"
        case let (minor?, nil):
            "\(platform) \(major).\(minor)"
        case let (minor?, patch?):
            "\(platform) \(major).\(minor).\(patch)"
        }
    }
}
