import SimphonyCore
import SimphonyModel

@main
struct SimphonyCLI {
    static func main() {
        let planner = SimphonyPlanner()
        let constraint = planner.effectiveConstraint(for: [
            RuntimeConstraint(.iOS(17), .iOS(27)),
            RuntimeConstraint(.iOS(27, 3)),
        ])
        print("Simphony CLI v0.1.0-poc1 (\(constraint?.description ?? "unconstrained"))")
    }
}
