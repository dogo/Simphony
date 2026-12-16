import Foundation
import SimphonyModel

public struct PlanMatrixFormatter: Sendable {
    public init() {}

    public func format(_ plan: ExecutionPlan) -> String {
        var lines: [String] = []

        let modeTag = plan.validationMode == .provisional
            ? "PROVISIONAL (static discovery; no build executed)"
            : "VALIDATED (correlated with Xcode inventory)"

        lines.append("Simphony Execution Plan [\(modeTag)]")
        lines.append("Scheme: \(plan.scheme) (\(plan.buildConfiguration))")
        if let defaultRuntime = plan.defaultRuntimeDescription {
            lines.append("Default runtime: \(defaultRuntime)")
        }

        if !plan.groups.isEmpty {
            lines.append("")
            lines.append("Destinations:")
            for group in plan.groups {
                lines.append("  - \(group.runtimeName) (\(group.runtimeVersion)): \(group.deviceName) [\(group.deviceUDID)] — \(group.testIdentifiers.count) test(s)")
            }
        }

        let runtimeColumns = plan.groups.map(\.runtimeVersion)
        let columnHeaders = runtimeColumns.map { "iOS \($0)" }

        let visibleEntries = plan.entries.filter { $0.status != .filteredOut }
        if !visibleEntries.isEmpty && !runtimeColumns.isEmpty {
            lines.append("")
            lines.append("Test Execution Matrix:")

            let testColWidth = max(
                "Test".count,
                visibleEntries.map(\.identifier.count).max() ?? 4
            )
            let colWidths = columnHeaders.map { max($0.count, 5) }

            let headerCells = [pad("Test", to: testColWidth)]
                + zip(columnHeaders, colWidths).map { pad($0, to: $1) }
            let separatorCells = [String(repeating: "-", count: testColWidth)]
                + colWidths.map { String(repeating: "-", count: $0) }

            lines.append("| " + headerCells.joined(separator: " | ") + " |")
            lines.append("| " + separatorCells.joined(separator: " | ") + " |")

            for entry in visibleEntries {
                var rowCells = [pad(entry.identifier, to: testColWidth)]
                for (version, width) in zip(runtimeColumns, colWidths) {
                    let symbol = entry.scheduledRuntimes.contains(version) ? "✓" : "—"
                    rowCells.append(pad(symbol, to: width))
                }
                lines.append("| " + rowCells.joined(separator: " | ") + " |")
            }
        }

        let filteredCount = plan.entries.filter { $0.status == .filteredOut }.count
        if filteredCount > 0 {
            lines.append("")
            lines.append("Filtered out: \(filteredCount) test(s)")
        }

        if !plan.missingRequirements.isEmpty {
            lines.append("")
            lines.append("Missing runtimes (policy: \(plan.missingRuntimePolicy.rawValue)):")
            for missing in plan.missingRequirements {
                lines.append("  - \(missing.requestedConstraint): affects \(missing.testIdentifiers.count) test(s)")
            }
        }

        if !plan.diagnostics.isEmpty {
            lines.append("")
            lines.append("Diagnostics:")
            for diagnostic in plan.diagnostics {
                lines.append("  - \(diagnostic.description)")
            }
        }

        return lines.joined(separator: "\n")
    }

    private func pad(_ text: String, to width: Int) -> String {
        if text.count >= width {
            return text
        }
        return text + String(repeating: " ", count: width - text.count)
    }
}
