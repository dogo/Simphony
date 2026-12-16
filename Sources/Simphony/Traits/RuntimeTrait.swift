import SimphonyModel
import Testing

public typealias RuntimePlatform = SimphonyModel.RuntimePlatform
public typealias OSVersion = SimphonyModel.OSVersion
public typealias RuntimeVersion = SimphonyModel.RuntimeVersion
public typealias RuntimeEnvironment = SimphonyModel.RuntimeEnvironment
public typealias RuntimeConstraint = SimphonyModel.RuntimeConstraint

extension Trait where Self == ConditionTrait {
    public static func runtime(
        _ versions: RuntimeVersion...,
        sourceLocation: SourceLocation = #_sourceLocation
    ) -> Self {
        runtime(versions, sourceLocation: sourceLocation)
    }

    public static func runtime(
        _ versions: [RuntimeVersion],
        sourceLocation: SourceLocation = #_sourceLocation
    ) -> Self {
        let constraint = RuntimeConstraint(versions)
        let environment = RuntimeEnvironment.current
        let reason = Comment(rawValue: constraint.skipReason(for: environment))
        return .enabled(
            if: constraint.matches(environment),
            reason,
            sourceLocation: sourceLocation
        )
    }
}
