import SimphonyModel
import Testing

@Suite("SimphonyModel matching and intersection")
struct RuntimeConstraintTests {
    @Test("Major prefix matches any minor and patch")
    func majorPrefixMatching() {
        let constraint = RuntimeVersion.iOS(27)
        #expect(constraint.matches(platform: .iOS, version: OSVersion(major: 27, minor: 0, patch: 0)))
        #expect(constraint.matches(platform: .iOS, version: OSVersion(major: 27, minor: 3, patch: 0)))
        #expect(constraint.matches(platform: .iOS, version: OSVersion(major: 27, minor: 3, patch: 2)))
        #expect(!constraint.matches(platform: .iOS, version: OSVersion(major: 17, minor: 0, patch: 0)))
    }

    @Test("Minor prefix matches any patch within that minor")
    func minorPrefixMatching() {
        let constraint = RuntimeVersion.iOS(27, 3)
        #expect(constraint.matches(platform: .iOS, version: OSVersion(major: 27, minor: 3, patch: 0)))
        #expect(constraint.matches(platform: .iOS, version: OSVersion(major: 27, minor: 3, patch: 4)))
        #expect(!constraint.matches(platform: .iOS, version: OSVersion(major: 27, minor: 2, patch: 0)))
        #expect(!constraint.matches(platform: .iOS, version: OSVersion(major: 17, minor: 3, patch: 0)))
    }

    @Test("Patch constraint matches only exact version")
    func patchExactMatching() {
        let constraint = RuntimeVersion.iOS(27, 3, 0)
        #expect(constraint.matches(platform: .iOS, version: OSVersion(major: 27, minor: 3, patch: 0)))
        #expect(!constraint.matches(platform: .iOS, version: OSVersion(major: 27, minor: 3, patch: 1)))
    }

    @Test("Versions inside one constraint act as OR union")
    func unionMatching() {
        let constraint = RuntimeConstraint(.iOS(17), .iOS(27, 3))
        let ios17 = RuntimeEnvironment(platform: .iOS, version: OSVersion(major: 17, minor: 0, patch: 0))
        let ios27_3 = RuntimeEnvironment(platform: .iOS, version: OSVersion(major: 27, minor: 3, patch: 0))
        let ios27_2 = RuntimeEnvironment(platform: .iOS, version: OSVersion(major: 27, minor: 2, patch: 0))

        #expect(constraint.matches(ios17))
        #expect(constraint.matches(ios27_3))
        #expect(!constraint.matches(ios27_2))
        #expect(!constraint.matches(nil))
    }

    @Test("Nested suite and test constraints intersect with AND semantics")
    func nestedIntersection() {
        let outer = RuntimeConstraint(.iOS(17), .iOS(27))
        let inner = RuntimeConstraint(.iOS(27, 3))
        let leaf = RuntimeConstraint(.iOS(27, 3, 0))

        let resolved = RuntimeConstraint.intersect([outer, inner, leaf])
        #expect(resolved == RuntimeConstraint(.iOS(27, 3, 0)))
    }

    @Test("Disjoint constraints produce an empty intersection")
    func emptyIntersection() {
        let suite = RuntimeConstraint(.iOS(17))
        let test = RuntimeConstraint(.iOS(27))

        let resolved = suite.intersecting(test)
        #expect(resolved.isEmpty)
    }

    @Test("OSVersion compares components numerically")
    func osVersionComparison() {
        #expect(OSVersion(major: 17, minor: 0, patch: 0) < OSVersion(major: 27, minor: 3, patch: 0))
        #expect(OSVersion(major: 18, minor: 2, patch: 0) < OSVersion(major: 18, minor: 10, patch: 0))
        #expect(OSVersion(major: 27, minor: 3, patch: 0) < OSVersion(major: 27, minor: 3, patch: 1))
    }
}
