import Foundation

public enum RuntimeBadge {
    public static func label(for majorVersion: Int) -> String {
        switch majorVersion {
        case ..<18:
            "legacy-ios-\(majorVersion)"
        case 18 ..< 26:
            "modern-ios-\(majorVersion)"
        case 26:
            "ios26-\(majorVersion)"
        default:
            "nextgen-ios-\(majorVersion)"
        }
    }

    public static func currentLabel() -> String {
        label(for: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }
}
