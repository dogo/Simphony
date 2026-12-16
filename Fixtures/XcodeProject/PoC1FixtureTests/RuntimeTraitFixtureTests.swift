import Foundation
import Simphony
import Testing

@Suite("PoC 1 — Top-level Runtime Trait Checks")
struct TopLevelRuntimeTests {
    @Test("Unconstrained test runs on every simulator")
    func unconstrainedRunsEverywhere() {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #expect(major == 17 || major == 27)
    }

    @Test("Major iOS 17 only", .runtime(.iOS(17)))
    func majorIOS17Only() {
        #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 17)
    }

    @Test("Major iOS 27 only", .runtime(.iOS(27)))
    func majorIOS27Only() {
        #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27)
    }

    @Test("Union OR across iOS 17 and iOS 27", .runtime(.iOS(17), .iOS(27)))
    func unionIOS17Or27() {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #expect(major == 17 || major == 27)
    }

    @Test("Minor iOS 27.3 matches 27.3.x", .runtime(.iOS(27, 3)))
    func minorIOS27_3() {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #expect(v.majorVersion == 27 && v.minorVersion == 3)
    }

    @Test("Minor iOS 27.2 skipped on 17.0 and 27.3", .runtime(.iOS(27, 2)))
    func minorIOS27_2NeverMatchesHere() {
        Issue.record("Should have been skipped on iOS 17.0 and iOS 27.3")
    }

    @Test("Minor iOS 17.0 matches 17.0.x", .runtime(.iOS(17, 0)))
    func minorIOS17_0() {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #expect(v.majorVersion == 17 && v.minorVersion == 0)
    }

    @Test("Minor iOS 17.1 skipped on 17.0 and 27.3", .runtime(.iOS(17, 1)))
    func minorIOS17_1NeverMatchesHere() {
        Issue.record("Should have been skipped on iOS 17.0 and iOS 27.3")
    }

    @Test("Patch iOS 27.3.0 matches exact", .runtime(.iOS(27, 3, 0)))
    func patchIOS27_3_0() {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #expect(v.majorVersion == 27 && v.minorVersion == 3 && v.patchVersion == 0)
    }

    @Test("Patch iOS 27.3.1 skipped on 27.3.0", .runtime(.iOS(27, 3, 1)))
    func patchIOS27_3_1NeverMatchesHere() {
        Issue.record("Should have been skipped on iOS 27.3.0")
    }

    @Test("Patch iOS 17.0.0 matches exact", .runtime(.iOS(17, 0, 0)))
    func patchIOS17_0_0() {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #expect(v.majorVersion == 17 && v.minorVersion == 0 && v.patchVersion == 0)
    }

    @Test("Overlapping traits on same test intersect with AND", .runtime(.iOS(17), .iOS(27)), .runtime(.iOS(27, 3)))
    func overlappingTraitsAND() {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #expect(v.majorVersion == 27 && v.minorVersion == 3)
    }

    @Test("Disjoint traits on same test produce empty intersection", .runtime(.iOS(17)), .runtime(.iOS(27)))
    func disjointTraitsOnSameTest() {
        Issue.record("Disjoint runtime traits must skip on every runtime")
    }

    @Test("Parameterized test respects runtime trait", .runtime(.iOS(27, 3)), arguments: ["push", "modal"])
    func parameterizedOnIOS27_3(style: String) {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #expect(v.majorVersion == 27 && v.minorVersion == 3)
        #expect(!style.isEmpty)
    }
}

@Suite("PoC 1 — Outer Suite (iOS 17 or 27)", .runtime(.iOS(17), .iOS(27)))
struct OuterNavigationSuite {
    @Test("Inherits outer suite runtime")
    func inheritsOuterSuite() {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #expect(major == 17 || major == 27)
    }

    @Test("Narrows outer suite to iOS 27", .runtime(.iOS(27)))
    func narrowsToIOS27() {
        #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27)
    }

    @Test("Narrows outer suite to iOS 17", .runtime(.iOS(17)))
    func narrowsToIOS17() {
        #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 17)
    }

    @Suite("Inner Suite (iOS 27)", .runtime(.iOS(27)))
    struct InnerIOS27Suite {
        @Test("Inherits both outer and inner suite")
        func inheritsInnerAndOuter() {
            #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27)
        }

        @Test("Narrows inner suite to iOS 27.3", .runtime(.iOS(27, 3)))
        func narrowsToMinor27_3() {
            let v = ProcessInfo.processInfo.operatingSystemVersion
            #expect(v.majorVersion == 27 && v.minorVersion == 3)
        }

        @Test("Disjoint child test inside iOS 27 inner suite is skipped everywhere", .runtime(.iOS(17)))
        func emptyIntersectionWithInnerSuite() {
            Issue.record("Intersection of outer(17|27) AND inner(27) AND test(17) is empty")
        }
    }
}

@Suite("PoC 2 — Overloaded Tests")
struct OverloadedRuntimeTests {
    @Test("Overload without parameters", .runtime(.iOS(17), .iOS(27)))
    func overloaded() {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #expect(major == 17 || major == 27)
    }

    @Test("Overload with Int parameter", .runtime(.iOS(27)), arguments: [42])
    func overloaded(value: Int) {
        #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27)
        #expect(value == 42)
    }

    @Test("Overload with String parameter", .runtime(.iOS(17)), arguments: ["legacy"])
    func overloaded(label: String) {
        #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 17)
        #expect(label == "legacy")
    }
}

@Test("Top-level free function on iOS 27.3", .runtime(.iOS(27, 3)))
func freeFunctionOnIOS27_3() {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    #expect(v.majorVersion == 27 && v.minorVersion == 3)
}
