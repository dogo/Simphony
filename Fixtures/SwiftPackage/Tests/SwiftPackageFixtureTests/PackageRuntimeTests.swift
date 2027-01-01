import Foundation
import Simphony
import SwiftPackageFixture
import Testing

@Suite("Standalone Package Runtime Tests")
struct PackageRuntimeTests {
    @Test("Unconstrained package test runs on default runtime")
    func unconstrainedRunsOnDefaultRuntime() {
        #expect(!RuntimeBadge.currentLabel().isEmpty)
    }

    @Test("Runs on iOS 17", .runtime(.iOS(17)))
    func runsOnIOS17() {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #expect(major == 17)
        #expect(RuntimeBadge.label(for: major) == "legacy-ios-17")
    }

    @Test("Runs on iOS 26", .runtime(.iOS(26)))
    func runsOnIOS26() {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #expect(major == 26)
        #expect(RuntimeBadge.label(for: major) == "ios26-26")
    }

    @Test("Runs on iOS 27", .runtime(.iOS(27)))
    func runsOnIOS27() {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #expect(major == 27)
        #expect(RuntimeBadge.label(for: major) == "nextgen-ios-27")
    }

    @Test("Runs on iOS 27.3", .runtime(.iOS(27, 3)))
    func runsOnIOS27_3() {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #expect(v.majorVersion == 27 && v.minorVersion == 3)
    }
}

@Suite("Nested Package Suite", .runtime(.iOS(17), .iOS(26), .iOS(27)))
struct NestedPackageSuite {
    @Test("Inherits union runtime from suite")
    func inheritsSuiteRuntime() {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #expect(major == 17 || major == 26 || major == 27)
    }

    @Suite("Inner iOS 27 Suite", .runtime(.iOS(27)))
    struct InnerSuite {
        @Test("Narrows to iOS 27")
        func narrowsToIOS27() {
            #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27)
        }
    }
}

@Test("Package free function on iOS 27", .runtime(.iOS(27)))
func packageFreeFunctionOnIOS27() {
    #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27)
}
