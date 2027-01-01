import Foundation
import Simphony
import SwiftPackageFixture
import Testing

@Suite("Extra Package Target Tests")
struct ExtraPackageTests {
    @Test("Extra target unconstrained check")
    func extraUnconstrained() {
        #expect(RuntimeBadge.label(for: 18) == "modern-ios-18")
    }

    @Test("Extra target on iOS 17", .runtime(.iOS(17)))
    func extraTargetIOS17() {
        #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 17)
    }

    @Test("Extra target on iOS 26", .runtime(.iOS(26)))
    func extraTargetIOS26() {
        #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26)
    }

    @Test("Extra target on iOS 27", .runtime(.iOS(27)))
    func extraTargetIOS27() {
        #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27)
    }
}
