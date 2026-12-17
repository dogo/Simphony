import Foundation

public struct JUnitReportFormatter: Sendable {
    public init() {}

    public func format(_ report: SimphonyReport) -> String {
        var lines: [String] = []
        lines.append(#"<?xml version="1.0" encoding="UTF-8"?>"#)

        let needsInfrastructureCase = report.tests.isEmpty && (!report.errors.isEmpty || report.exitCode != 0)
        let totalTests = report.tests.count + (needsInfrastructureCase ? 1 : 0)
        let totalFailures = report.totals.failed
        let totalErrors = report.totals.executionError + (needsInfrastructureCase ? 1 : 0)
        let totalSkipped = report.totals.skipped + report.totals.missingRuntime
        let totalTime = String(format: "%.3f", report.totalDurationSeconds)

        lines.append(
            #"<testsuites name="\#(escapeXML("Simphony - \(report.scheme)"))" tests="\#(totalTests)" failures="\#(totalFailures)" errors="\#(totalErrors)" skipped="\#(totalSkipped)" time="\#(totalTime)">"#
        )

        struct SuiteGroupKey: Hashable {
            let runtimeLabel: String
            let target: String
        }

        let grouped = Dictionary(grouping: report.tests) { record -> SuiteGroupKey in
            SuiteGroupKey(runtimeLabel: runtimeLabel(for: record), target: record.target)
        }

        let sortedKeys = grouped.keys.sorted { lhs, rhs in
            if lhs.runtimeLabel != rhs.runtimeLabel {
                return lhs.runtimeLabel < rhs.runtimeLabel
            }
            return lhs.target < rhs.target
        }

        for key in sortedKeys {
            let records = (grouped[key] ?? []).sorted { $0.identifier < $1.identifier }
            let failures = records.filter { $0.status == .failed }.count
            let errors = records.filter { $0.status == .executionError }.count
            let skipped = records.filter { $0.status == .skipped || $0.status == .missingRuntime }.count
            let duration = records.reduce(0.0) { $0 + $1.durationSeconds }
            let suiteName = "\(key.target) [\(key.runtimeLabel)]"

            lines.append(
                #"  <testsuite name="\#(escapeXML(suiteName))" tests="\#(records.count)" failures="\#(failures)" errors="\#(errors)" skipped="\#(skipped)" time="\#(String(format: "%.3f", duration))">"#
            )

            for record in records {
                let runtimeTag = runtimeLabel(for: record)
                let className = if record.suite.isEmpty {
                    "\(record.target) [\(runtimeTag)]"
                } else {
                    "\(record.target).\(record.suite.replacingOccurrences(of: "/", with: ".")) [\(runtimeTag)]"
                }
                let funcPart = String(record.identifier.split(separator: "/").last ?? Substring(record.identifier))
                let testName = "\(funcPart) [\(runtimeTag)]"
                let timeStr = String(format: "%.3f", record.durationSeconds)

                switch record.status {
                case .passed:
                    lines.append(
                        #"    <testcase classname="\#(escapeXML(className))" name="\#(escapeXML(testName))" time="\#(timeStr)"/>"#
                    )
                case .failed:
                    lines.append(
                        #"    <testcase classname="\#(escapeXML(className))" name="\#(escapeXML(testName))" time="\#(timeStr)">"#
                    )
                    let message = record.diagnostics.first ?? "Test failed"
                    let detail = record.diagnostics.joined(separator: "\n")
                    lines.append(
                        #"      <failure message="\#(escapeXML(message))">\#(escapeXML(detail))</failure>"#
                    )
                    lines.append("    </testcase>")
                case .executionError:
                    lines.append(
                        #"    <testcase classname="\#(escapeXML(className))" name="\#(escapeXML(testName))" time="\#(timeStr)">"#
                    )
                    let message = record.diagnostics.first ?? "Execution failure"
                    let detail = record.diagnostics.joined(separator: "\n")
                    lines.append(
                        #"      <error message="\#(escapeXML(message))">\#(escapeXML(detail))</error>"#
                    )
                    lines.append("    </testcase>")
                case .skipped, .missingRuntime:
                    lines.append(
                        #"    <testcase classname="\#(escapeXML(className))" name="\#(escapeXML(testName))" time="\#(timeStr)">"#
                    )
                    let message = record.diagnostics.first
                        ?? (record.status == .missingRuntime ? "Missing required runtime" : "Skipped")
                    lines.append(
                        #"      <skipped message="\#(escapeXML(message))"/>"#
                    )
                    lines.append("    </testcase>")
                }
            }

            lines.append("  </testsuite>")
        }

        if needsInfrastructureCase {
            let message = report.errors.first ?? "Simphony exited with code \(report.exitCode) before running tests."
            let detail = report.errors.isEmpty ? message : report.errors.joined(separator: "\n")
            lines.append(
                #"  <testsuite name="Simphony [infrastructure]" tests="1" failures="0" errors="1" skipped="0" time="\#(totalTime)">"#
            )
            lines.append(
                #"    <testcase classname="Simphony" name="execution" time="\#(totalTime)">"#
            )
            lines.append(
                #"      <error message="\#(escapeXML(message))">\#(escapeXML(detail))</error>"#
            )
            lines.append("    </testcase>")
            lines.append("  </testsuite>")
        }

        lines.append("</testsuites>")
        return lines.joined(separator: "\n") + "\n"
    }

    private func runtimeLabel(for record: TestExecutionRecord) -> String {
        if let runtime = record.effectiveRuntime {
            return "iOS \(runtime)"
        }
        if let missing = record.missingConstraint, !missing.isEmpty {
            return "missing-runtime: \(missing)"
        }
        return "missing-runtime"
    }

    private func escapeXML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
