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

        if let coverage = report.coverage {
            lines.append("")
            let header = coverage.isPartial ? "Code Coverage (Partial):" : "Code Coverage:"
            lines.append(header)
            for runtime in coverage.runtimes {
                if runtime.hasCoverage {
                    let pct = String(format: "%.2f%%", runtime.lineCoverage * 100)
                    lines.append("  \(runtime.runtimeName) (\(runtime.runtimeVersion)): \(pct) (\(runtime.coveredLines)/\(runtime.executableLines) lines)")
                } else {
                    lines.append("  \(runtime.runtimeName) (\(runtime.runtimeVersion)): unavailable")
                }
            }
            if coverage.executableLines > 0 {
                let combinedPct = String(format: "%.2f%%", coverage.lineCoverage * 100)
                lines.append("  Combined: \(combinedPct) (\(coverage.coveredLines)/\(coverage.executableLines) lines)")
            } else {
                lines.append("  Combined: unavailable")
            }
            if coverage.isPartial {
                if !coverage.missingRuntimes.isEmpty {
                    lines.append("  ! Partial coverage — missing: \(coverage.missingRuntimes.joined(separator: ", "))")
                }
                if !coverage.incompleteRuntimes.isEmpty {
                    lines.append("  ! Partial coverage — incomplete: \(coverage.incompleteRuntimes.joined(separator: ", "))")
                }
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
        if let combinedXCResultPath = report.combinedXCResultPath {
            lines.append("Combined XCResult: \(combinedXCResultPath)")
        }
        if let coverage = report.coverage {
            if let jsonPath = coverage.combinedJSONPath {
                lines.append("Coverage JSON: \(jsonPath)")
            }
            if let coberturaPath = coverage.coberturaXMLPath {
                lines.append("Coverage Cobertura: \(coberturaPath)")
            }
        }

        return lines.joined(separator: "\n")
    }
}
