import Simphony
import Testing

@Suite("Simphony Trait API")
struct RuntimeTraitTests {
    @Test("Consumer accesses RuntimeVersion via Simphony without importing SimphonyModel")
    func reexportedTypesAccessible() {
        let version: RuntimeVersion = .iOS(27, 3)
        let constraint = RuntimeConstraint(version)
        let env = RuntimeEnvironment(platform: .iOS, version: OSVersion(major: 27, minor: 3, patch: 0))
        #expect(constraint.matches(env))
    }

    @Test(.runtime(.iOS(17)))
    func ios17OnlyIsSkippedOnNonIOS17() {
        let current = RuntimeEnvironment.current
        #expect(current?.platform == .iOS)
        #expect(current?.version.major == 17)
    }

    @Test(.runtime(.iOS(27, 3)))
    func ios27_3OnlyIsSkippedOnNonIOS27_3() {
        let current = RuntimeEnvironment.current
        #expect(current?.platform == .iOS)
        #expect(current?.version.major == 27)
        #expect(current?.version.minor == 3)
    }
}
