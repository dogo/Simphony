import Foundation
import Simphony
import Testing
import TuistFixtureKit

@Suite("Tuist Fixture Runtime Suite", .runtime(.iOS(17), .iOS(27)))
struct TuistRuntimeTests {
    @Test("Greeting works on iOS 17", .runtime(.iOS(17)))
    func greetingOnIOS17() {
        #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 17)
        #expect(Greeting().message(for: "iOS 17") == "Hello, iOS 17")
    }

    @Test("Greeting works on iOS 27.3", .runtime(.iOS(27, 3)))
    func greetingOnIOS27_3() {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #expect(v.majorVersion == 27 && v.minorVersion == 3)
        #expect(Greeting().message(for: "iOS 27.3") == "Hello, iOS 27.3")
    }

    @Suite("Nested Tuist Suite", .runtime(.iOS(27)))
    struct NestedTuistSuite {
        @Test("Nested test on iOS 27")
        func nestedOnIOS27() {
            #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27)
        }
    }
}

@Test("Unconstrained Tuist test")
func unconstrainedTuistTest() {
    #expect(Greeting().message(for: "Simphony") == "Hello, Simphony")
}
