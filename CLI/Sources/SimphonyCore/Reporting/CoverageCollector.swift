import CryptoKit
import Foundation
import SimphonyModel

public struct RuntimeCoverageInput: Sendable, Hashable {
    public let runtimeVersion: OSVersion
    public let runtimeName: String
    public let slug: String
    public let xcresultPath: String?
    public let executionIncomplete: Bool
    public let incompletenessReason: String?
    public let derivedDataPath: String?
    public let usedIndependentRebuild: Bool

    public init(
        runtimeVersion: OSVersion,
        runtimeName: String,
        slug: String,
        xcresultPath: String?,
        executionIncomplete: Bool = false,
        incompletenessReason: String? = nil,
        derivedDataPath: String? = nil,
        usedIndependentRebuild: Bool = false
    ) {
        self.runtimeVersion = runtimeVersion
        self.runtimeName = runtimeName
        self.slug = slug
        self.xcresultPath = xcresultPath
        self.executionIncomplete = executionIncomplete
        self.incompletenessReason = incompletenessReason
        self.derivedDataPath = derivedDataPath
        self.usedIndependentRebuild = usedIndependentRebuild
    }
}

public struct CoverageCollectionResult: Sendable, Hashable {
    public let combined: CombinedCoverageReport
    public let perRuntimeReports: [PerRuntimeCoverageArtifact]
    public let warnings: [String]
    public let errors: [String]

    public var hasCollectionErrors: Bool {
        !errors.isEmpty
    }

    public var hasValidCoverage: Bool {
        !perRuntimeReports.isEmpty
    }

    public init(
        combined: CombinedCoverageReport,
        perRuntimeReports: [PerRuntimeCoverageArtifact],
        warnings: [String],
        errors: [String] = []
    ) {
        self.combined = combined
        self.perRuntimeReports = perRuntimeReports
        self.warnings = warnings
        self.errors = errors
    }
}

public struct PerRuntimeCoverageArtifact: Sendable, Hashable {
    public let slug: String
    public let runtimeName: String
    public let report: RuntimeCoverageReport

    public init(slug: String, runtimeName: String = "", report: RuntimeCoverageReport) {
        self.slug = slug
        self.runtimeName = runtimeName.isEmpty ? report.runtimeName : runtimeName
        self.report = report
    }
}

public enum CoverageCollectorError: Error, Sendable, Equatable, CustomStringConvertible {
    case toolFailed(String)
    case decodingFailed(String)

    public var description: String {
        switch self {
        case let .toolFailed(reason):
            "xccov failed: \(reason)"
        case let .decodingFailed(reason):
            "Failed to decode xccov JSON: \(reason)"
        }
    }
}

public struct CoverageCollector: Sendable {
    private let processRunner: any ProcessRunning
    private let merger: XCResultMerger
    private let xcrunPath: String

    public init(
        processRunner: any ProcessRunning = SystemProcessRunner(),
        merger: XCResultMerger? = nil,
        xcrunPath: String = "/usr/bin/xcrun"
    ) {
        self.processRunner = processRunner
        self.merger = merger ?? XCResultMerger(processRunner: processRunner, xcrunPath: xcrunPath)
        self.xcrunPath = xcrunPath
    }

    public func collect(
        inputs: [RuntimeCoverageInput],
        missingRuntimeLabels: [String] = [],
        primaryDerivedDataPath: String? = nil,
        coverageRuntimesDirectory: URL
    ) async throws -> CoverageCollectionResult {
        var missingRuntimes = missingRuntimeLabels
        var incompleteRuntimes: [String] = []
        var partialReasons: [String] = missingRuntimeLabels.map { "missing-runtime: \($0)" }
        var warnings: [String] = []
        var errors: [String] = []
        var runtimeSummaries: [RuntimeCoverageSummary] = []
        var perRuntimeArtifacts: [PerRuntimeCoverageArtifact] = []
        var collectedArchives: [[String: [LineCoverage]]] = []
        var combinedTargetMembership: [String: Set<String>] = [:]
        var contentAvailabilitySupported = true

        for input in inputs {
            try Task.checkCancellation()

            guard let xcresultPath = input.xcresultPath else {
                missingRuntimes.append(input.runtimeName)
                partialReasons.append("missing-coverage: \(input.runtimeName)")
                let reason = "Coverage unavailable for \(input.runtimeName): no xcresult bundle was produced."
                errors.append(reason)
                runtimeSummaries.append(
                    RuntimeCoverageSummary(
                        runtimeVersion: input.runtimeVersion,
                        runtimeName: input.runtimeName,
                        hasCoverage: false,
                        coveredLines: 0,
                        executableLines: 0,
                        reportPath: nil
                    )
                )
                continue
            }

            if contentAvailabilitySupported {
                let availability: XCResultContentAvailability?
                do {
                    availability = try await merger.contentAvailability(xcresultPath: xcresultPath)
                } catch is CancellationError {
                    throw CancellationError()
                } catch XCResultMergeError.unsupportedCommand {
                    // Xcode 16.0-16.2 lacks `xcresulttool get content-availability`; fall back directly to `xccov`.
                    contentAvailabilitySupported = false
                    availability = nil
                } catch {
                    missingRuntimes.append(input.runtimeName)
                    partialReasons.append("coverage-error: \(input.runtimeName)")
                    errors.append("Failed to inspect coverage availability for \(input.runtimeName): \(error)")
                    runtimeSummaries.append(
                        RuntimeCoverageSummary(
                            runtimeVersion: input.runtimeVersion,
                            runtimeName: input.runtimeName,
                            hasCoverage: false,
                            coveredLines: 0,
                            executableLines: 0,
                            reportPath: nil
                        )
                    )
                    continue
                }

                if let availability, !availability.hasCoverage {
                    missingRuntimes.append(input.runtimeName)
                    partialReasons.append("missing-coverage: \(input.runtimeName)")
                    errors.append("Coverage data is missing in xcresult for \(input.runtimeName) (hasCoverage: false).")
                    runtimeSummaries.append(
                        RuntimeCoverageSummary(
                            runtimeVersion: input.runtimeVersion,
                            runtimeName: input.runtimeName,
                            hasCoverage: false,
                            coveredLines: 0,
                            executableLines: 0,
                            reportPath: nil
                        )
                    )
                    continue
                }
            }

            let rawArchive: [String: [LineCoverage]]
            do {
                rawArchive = try await loadArchive(xcresultPath: xcresultPath)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                missingRuntimes.append(input.runtimeName)
                partialReasons.append("coverage-error: \(input.runtimeName)")
                errors.append("Failed to extract code coverage archive for \(input.runtimeName): \(error)")
                runtimeSummaries.append(
                    RuntimeCoverageSummary(
                        runtimeVersion: input.runtimeVersion,
                        runtimeName: input.runtimeName,
                        hasCoverage: false,
                        coveredLines: 0,
                        executableLines: 0,
                        reportPath: nil
                    )
                )
                continue
            }

            let executableCount = rawArchive.values.reduce(0) { sum, lines in
                sum + lines.filter(\.isExecutable).count
            }
            guard !rawArchive.isEmpty, executableCount > 0 else {
                missingRuntimes.append(input.runtimeName)
                partialReasons.append("empty-coverage: \(input.runtimeName)")
                errors.append("Coverage archive for \(input.runtimeName) contained zero executable lines.")
                runtimeSummaries.append(
                    RuntimeCoverageSummary(
                        runtimeVersion: input.runtimeVersion,
                        runtimeName: input.runtimeName,
                        hasCoverage: false,
                        coveredLines: 0,
                        executableLines: 0,
                        reportPath: nil
                    )
                )
                continue
            }

            let membershipOutcome = try await loadTargetMembership(
                xcresultPath: xcresultPath,
                runtimeName: input.runtimeName
            )
            if let membershipWarning = membershipOutcome.warning {
                warnings.append(membershipWarning)
            }

            let normalized = Self.normalizeRebuildDerivedDataPaths(
                archive: rawArchive,
                targetMembership: membershipOutcome.membership,
                runtimeDerivedDataPath: input.usedIndependentRebuild ? input.derivedDataPath : nil,
                primaryDerivedDataPath: primaryDerivedDataPath
            )
            if !normalized.unverifiedPaths.isEmpty {
                incompleteRuntimes.append(input.runtimeName)
                partialReasons.append("unverified-rebuild-paths: \(input.runtimeName)")
                errors.append(
                    "Independent rebuild for \(input.runtimeName) produced \(normalized.unverifiedPaths.count) DerivedData-scoped source path(s) whose identity could not be verified against the primary build; combined coverage is partial."
                )
            }

            if input.executionIncomplete {
                incompleteRuntimes.append(input.runtimeName)
                let reasonText = input.incompletenessReason ?? "not all scheduled tests completed"
                partialReasons.append("incomplete-execution: \(input.runtimeName)")
                warnings.append(
                    "Code coverage for \(input.runtimeName) is partial because test execution was incomplete (\(reasonText))."
                )
            }

            for (path, targets) in normalized.targetMembership {
                combinedTargetMembership[path, default: []].formUnion(targets)
            }
            collectedArchives.append(normalized.archive)

            let built = Self.buildFilesAndTargets(
                from: normalized.archive,
                targetMembership: normalized.targetMembership
            )
            let runtimeReport = RuntimeCoverageReport(
                runtimeVersion: input.runtimeVersion,
                runtimeName: input.runtimeName,
                targets: built.targets,
                files: built.files
            )
            let reportURL = coverageRuntimesDirectory.appendingPathComponent("\(input.slug).json")
            perRuntimeArtifacts.append(
                PerRuntimeCoverageArtifact(
                    slug: input.slug,
                    runtimeName: input.runtimeName,
                    report: runtimeReport
                )
            )
            runtimeSummaries.append(
                RuntimeCoverageSummary(
                    runtimeVersion: input.runtimeVersion,
                    runtimeName: input.runtimeName,
                    hasCoverage: true,
                    coveredLines: runtimeReport.coveredLines,
                    executableLines: runtimeReport.executableLines,
                    reportPath: reportURL.path
                )
            )
        }

        let mergedArchive = Self.mergeArchives(collectedArchives)
        let combinedBuilt = Self.buildFilesAndTargets(
            from: mergedArchive,
            targetMembership: combinedTargetMembership
        )

        let deduplicatedMissing = Self.deduplicatePreservingOrder(missingRuntimes)
        let deduplicatedIncomplete = Self.deduplicatePreservingOrder(incompleteRuntimes)
        let deduplicatedReasons = Self.deduplicatePreservingOrder(partialReasons)
        let isPartial = !deduplicatedMissing.isEmpty || !deduplicatedIncomplete.isEmpty

        if isPartial {
            var details: [String] = []
            if !deduplicatedMissing.isEmpty {
                details.append("missing coverage: \(deduplicatedMissing.joined(separator: ", "))")
            }
            if !deduplicatedIncomplete.isEmpty {
                details.append("incomplete coverage: \(deduplicatedIncomplete.joined(separator: ", "))")
            }
            warnings.append("Combined code coverage is partial (\(details.joined(separator: "; "))).")
        }

        if collectedArchives.isEmpty, !inputs.isEmpty, errors.isEmpty {
            errors.append("No code coverage data was collected from any executed runtime.")
        }

        let combined = CombinedCoverageReport(
            isPartial: isPartial,
            missingRuntimes: deduplicatedMissing,
            incompleteRuntimes: deduplicatedIncomplete,
            partialReasons: deduplicatedReasons,
            runtimes: runtimeSummaries,
            targets: combinedBuilt.targets,
            files: combinedBuilt.files
        )

        return CoverageCollectionResult(
            combined: combined,
            perRuntimeReports: perRuntimeArtifacts,
            warnings: warnings,
            errors: errors
        )
    }

    // MARK: - xccov Process Calls

    private func loadArchive(xcresultPath: String) async throws -> [String: [LineCoverage]] {
        try Task.checkCancellation()
        let args = XcodebuildCommandBuilder.xccovArchiveJSONArguments(xcresultPath: xcresultPath)
        let output = try await processRunner.run(executable: xcrunPath, arguments: args)
        guard output.exitCode == 0 else {
            let reason = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CoverageCollectorError.toolFailed(reason.isEmpty ? fallback : reason)
        }
        return try Self.parseArchiveJSON(output.stdout)
    }

    private struct TargetMembershipOutcome: Sendable {
        let membership: [String: Set<String>]
        let warning: String?
    }

    private func loadTargetMembership(
        xcresultPath: String,
        runtimeName: String
    ) async throws -> TargetMembershipOutcome {
        try Task.checkCancellation()
        let args = XcodebuildCommandBuilder.xccovReportJSONArguments(xcresultPath: xcresultPath)
        let output: ProcessOutput
        do {
            output = try await processRunner.run(executable: xcrunPath, arguments: args)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return TargetMembershipOutcome(
                membership: [:],
                warning: "Could not load target membership from xccov report for \(runtimeName) (\(error.localizedDescription)); falling back to 'default' target grouping."
            )
        }

        guard output.exitCode == 0 else {
            let stderr = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = stderr.isEmpty ? "exit \(output.exitCode)" : stderr
            return TargetMembershipOutcome(
                membership: [:],
                warning: "Could not load target membership from xccov report for \(runtimeName) (\(detail)); falling back to 'default' target grouping."
            )
        }

        do {
            let parsed = try Self.parseTargetMembershipJSON(output.stdout)
            return TargetMembershipOutcome(membership: parsed, warning: nil)
        } catch {
            return TargetMembershipOutcome(
                membership: [:],
                warning: "Could not decode target membership from xccov report for \(runtimeName) (\(error)); falling back to 'default' target grouping."
            )
        }
    }

    // MARK: - Rebuild Path Normalization

    public struct NormalizedRebuildResult: Sendable {
        public let archive: [String: [LineCoverage]]
        public let targetMembership: [String: Set<String>]
        public let unverifiedPaths: [String]
    }

    /// Re-maps DerivedData-scoped source paths from an independent rebuild back to the primary DerivedData path
    /// ONLY when both files exist on disk at the identical relative subpath and have identical SHA-256 content.
    /// Paths under DerivedData that cannot be verified are never guessed by basename and are returned in `unverifiedPaths`.
    public static func normalizeRebuildDerivedDataPaths(
        archive: [String: [LineCoverage]],
        targetMembership: [String: Set<String>],
        runtimeDerivedDataPath: String?,
        primaryDerivedDataPath: String?
    ) -> NormalizedRebuildResult {
        guard let runtimeDD = runtimeDerivedDataPath else {
            return NormalizedRebuildResult(
                archive: archive,
                targetMembership: targetMembership,
                unverifiedPaths: []
            )
        }

        let normalizedRuntimeDD = Self.trailingSlashPath(runtimeDD)
        let normalizedPrimaryDD = primaryDerivedDataPath.map(Self.trailingSlashPath)

        // If the runtime used the exact same DerivedData root, no remapping is needed.
        if let normalizedPrimaryDD, normalizedRuntimeDD == normalizedPrimaryDD {
            return NormalizedRebuildResult(
                archive: archive,
                targetMembership: targetMembership,
                unverifiedPaths: []
            )
        }

        var remappedArchive: [String: [LineCoverage]] = [:]
        var remappedMembership: [String: Set<String>] = [:]
        var unverified: [String] = []

        for path in archive.keys.sorted() {
            let lines = archive[path] ?? []
            guard path.hasPrefix(normalizedRuntimeDD) else {
                remappedArchive[path] = Self.mergeLineEntries(remappedArchive[path] ?? [], lines)
                if let targets = targetMembership[path] {
                    remappedMembership[path, default: []].formUnion(targets)
                }
                continue
            }

            let relativeSubpath = String(path.dropFirst(normalizedRuntimeDD.count))
            if let normalizedPrimaryDD {
                let candidatePrimaryPath = URL(fileURLWithPath: normalizedPrimaryDD + relativeSubpath)
                    .standardizedFileURL.path
                if Self.filesHaveIdenticalSHA256(path, candidatePrimaryPath) {
                    remappedArchive[candidatePrimaryPath] = Self.mergeLineEntries(
                        remappedArchive[candidatePrimaryPath] ?? [],
                        lines
                    )
                    if let targets = targetMembership[path] {
                        remappedMembership[candidatePrimaryPath, default: []].formUnion(targets)
                    }
                    continue
                }
            }

            unverified.append(path)
            remappedArchive[path] = Self.mergeLineEntries(remappedArchive[path] ?? [], lines)
            if let targets = targetMembership[path] {
                remappedMembership[path, default: []].formUnion(targets)
            }
        }

        return NormalizedRebuildResult(
            archive: remappedArchive,
            targetMembership: remappedMembership,
            unverifiedPaths: unverified.sorted()
        )
    }

    private static func trailingSlashPath(_ path: String) -> String {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        return standardized.hasSuffix("/") ? standardized : standardized + "/"
    }

    private static func filesHaveIdenticalSHA256(_ lhsPath: String, _ rhsPath: String) -> Bool {
        guard let lhsData = try? Data(contentsOf: URL(fileURLWithPath: lhsPath)),
              let rhsData = try? Data(contentsOf: URL(fileURLWithPath: rhsPath))
        else {
            return false
        }
        return SHA256.hash(data: lhsData) == SHA256.hash(data: rhsData)
    }

    // MARK: - Pure Parsing & Aggregation

    private struct RawArchiveLine: Decodable {
        let line: Int
        let isExecutable: Bool
        let executionCount: Int?
    }

    private struct RawReportDocument: Decodable {
        struct RawTarget: Decodable {
            struct RawFile: Decodable {
                let path: String
            }

            let name: String
            let files: [RawFile]
        }

        let targets: [RawTarget]
    }

    public static func parseArchiveJSON(_ data: Data) throws -> [String: [LineCoverage]] {
        let decoded: [String: [RawArchiveLine]]
        do {
            decoded = try JSONDecoder().decode([String: [RawArchiveLine]].self, from: data)
        } catch {
            throw CoverageCollectorError.decodingFailed(error.localizedDescription)
        }

        var result: [String: [LineCoverage]] = [:]
        result.reserveCapacity(decoded.count)
        for rawPath in decoded.keys.sorted() {
            let rawLines = decoded[rawPath] ?? []
            let canonicalPath = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            let incoming = rawLines.map { raw in
                LineCoverage(
                    line: raw.line,
                    isExecutable: raw.isExecutable,
                    executionCount: raw.isExecutable ? (raw.executionCount ?? 0) : 0
                )
            }
            result[canonicalPath] = Self.mergeLineEntries(result[canonicalPath] ?? [], incoming)
        }
        return result
    }

    public static func parseTargetMembershipJSON(_ data: Data) throws -> [String: Set<String>] {
        let decoded: RawReportDocument
        do {
            decoded = try JSONDecoder().decode(RawReportDocument.self, from: data)
        } catch {
            throw CoverageCollectorError.decodingFailed(error.localizedDescription)
        }

        var membership: [String: Set<String>] = [:]
        for target in decoded.targets {
            for file in target.files {
                let canonicalPath = URL(fileURLWithPath: file.path).standardizedFileURL.path
                membership[canonicalPath, default: []].insert(target.name)
            }
        }
        return membership
    }

    /// Merges per-runtime line archives by canonical file path and line number.
    /// Shared lines have their execution counts summed; exclusive lines are unioned;
    /// executable line counts are never averaged or duplicated across targets/overloads.
    public static func mergeArchives(
        _ archives: [[String: [LineCoverage]]]
    ) -> [String: [LineCoverage]] {
        var result: [String: [LineCoverage]] = [:]
        for archive in archives {
            for (path, lines) in archive {
                result[path] = Self.mergeLineEntries(result[path] ?? [], lines)
            }
        }
        return result
    }

    private static func mergeLineEntries(
        _ existing: [LineCoverage],
        _ incoming: [LineCoverage]
    ) -> [LineCoverage] {
        var byLine: [Int: LineCoverage] = [:]
        byLine.reserveCapacity(max(existing.count, incoming.count))
        for entry in existing + incoming {
            if let current = byLine[entry.line] {
                let isExecutable = current.isExecutable || entry.isExecutable
                let count = isExecutable ? (current.executionCount + entry.executionCount) : 0
                byLine[entry.line] = LineCoverage(
                    line: entry.line,
                    isExecutable: isExecutable,
                    executionCount: count
                )
            } else {
                byLine[entry.line] = entry
            }
        }
        return byLine.values.sorted { $0.line < $1.line }
    }

    public static func buildFilesAndTargets(
        from archive: [String: [LineCoverage]],
        targetMembership: [String: Set<String>]
    ) -> (files: [FileCoverage], targets: [TargetCoverage]) {
        let files: [FileCoverage] = archive.keys.sorted().map { path in
            let lines = archive[path] ?? []
            let targets = Array(targetMembership[path] ?? []).sorted()
            return FileCoverage(path: path, targets: targets, lines: lines)
        }

        var filesByTarget: [String: [FileCoverage]] = [:]
        for file in files {
            let assignedTargets = file.targets.isEmpty ? ["default"] : file.targets
            for targetName in assignedTargets {
                filesByTarget[targetName, default: []].append(file)
            }
        }

        let targets: [TargetCoverage] = filesByTarget.keys.sorted().map { targetName in
            let targetFiles = filesByTarget[targetName] ?? []
            let covered = targetFiles.reduce(0) { $0 + $1.coveredLines }
            let executable = targetFiles.reduce(0) { $0 + $1.executableLines }
            return TargetCoverage(
                name: targetName,
                coveredLines: covered,
                executableLines: executable,
                files: targetFiles.map(\.path)
            )
        }

        return (files: files, targets: targets)
    }

    private static func deduplicatePreservingOrder(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }
}
