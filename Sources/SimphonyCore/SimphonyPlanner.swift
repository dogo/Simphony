import SimphonyModel

public struct SimphonyPlanner: Sendable {
    public init() {}

    public func effectiveConstraint(for constraints: [RuntimeConstraint]) -> RuntimeConstraint? {
        RuntimeConstraint.intersect(constraints)
    }
}
