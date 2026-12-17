import Foundation

public struct ConsoleReportFormatter: Sendable {
    public init() {}

    public func format(_ report: SimphonyReport, outputDirectory: String? = nil) -> String {
        var lines: [String] = []
        lines.append("Simphony Test Summary — \(report.scheme) (\(report.buildConfiguration))")
        lines.append(String(repeating: "=", count: 64))

        if !report.runtimes.isEmpty {
            lines.append("")
            lines.append("| Runtime | Device | Passed | Failed | Skipped | Duration |")
            lines.append("| --- | --- | ---: | ---: | ---: | ---: |")
            for runtime in report.runtimes {
                let duration = String(format: "%.2fs", runtime.durationSeconds)
                lines.append(
                    "| \(runtime.runtimeName) (\(runtime.runtimeVersion)) | \(runtime.destination.deviceName) | \(runtime.passed) | \(runtime.failed) | \(runtime.skipped) | \(duration) |"
                )
            }
        }

        let failedRecords = report.tests.filter { $0.status == .failed || $0.status == .executionError }
        if !failedRecords.isEmpty {
            lines.append("")
            lines.append("Failed Tests (\(failedRecords.count)):")
            for record in failedRecords {
                let runtimeStr = record.effectiveRuntime.map { "iOS \($0)" } ?? "unknown"
                let detail = record.diagnostics.first.map { " — \($0)" } ?? ""
                lines.append("  ✗ [\(runtimeStr)] \(record.identifier)\(detail)")
            }
        }

        if !report.missingRequirements.isEmpty {
            lines.append("")
            lines.append("Missing Runtimes:")
            for missing in report.missingRequirements {
                lines.append("  ! \(missing.requestedConstraint): \(missing.testIdentifiers.count) test(s) not executed")
            }
        }

        if !report.warnings.isEmpty {
            lines.append("")
            lines.append("Warnings (\(report.warnings.count)):")
            for warning in report.warnings {
                lines.append("  ! \(warning)")
            }
        }

        if !report.errors.isEmpty {
            lines.append("")
            lines.append("Errors:")
            for error in report.errors {
                lines.append("  - \(error)")
            }
        }

        lines.append("")
        lines.append(
            "Total: \(report.totals.passed) passed, \(report.totals.failed) failed, \(report.totals.skipped) skipped"
                + (report.totals.missingRuntime > 0 ? ", \(report.totals.missingRuntime) missing-runtime" : "")
                + (report.totals.executionError > 0 ? ", \(report.totals.executionError) execution-error" : "")
                + " in \(String(format: "%.2fs", report.totalDurationSeconds)) (exit code \(report.exitCode))"
        )

        if let outputDirectory {
            lines.append("Artifacts: \(outputDirectory)")
        }

        return lines.joined(separator: "\n")
    }
}
