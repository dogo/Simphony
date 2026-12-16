import Foundation
import Simphony
import Testing

@Suite("PoC 2 — Second Target Suite")
struct ExtraTargetTests {
    @Test("Second target runs on iOS 17", .runtime(.iOS(17)))
    func secondTargetIOS17() {
        #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 17)
    }

    @Test("Second target runs on iOS 27.3", .runtime(.iOS(27, 3)))
    func secondTargetIOS27_3() {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #expect(v.majorVersion == 27 && v.minorVersion == 3)
    }
}
