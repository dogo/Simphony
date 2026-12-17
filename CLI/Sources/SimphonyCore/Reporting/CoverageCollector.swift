import Foundation
import SimphonyModel

public struct RuntimeCoverageInput: Sendable, Hashable {
    public let runtimeVersion: OSVersion
    public let runtimeName: String
    public let slug: String
    public let xcresultPath: String?

    public init(
        runtimeVersion: OSVersion,
        runtimeName: String,
        slug: String,
        xcresultPath: String?
    ) {
        self.runtimeVersion = runtimeVersion
        self.runtimeName = runtimeName
        self.slug = slug
        self.xcresultPath = xcresultPath
    }
}

public struct CoverageCollectionResult: Sendable, Hashable {
    public let combined: CombinedCoverageReport
    public let perRuntimeReports: [PerRuntimeCoverageArtifact]
    public let warnings: [String]

    public init(
        combined: CombinedCoverageReport,
        perRuntimeReports: [PerRuntimeCoverageArtifact],
        warnings: [String]
    ) {
        self.combined = combined
        self.perRuntimeReports = perRuntimeReports
        self.warnings = warnings
    }
}

public struct PerRuntimeCoverageArtifact: Sendable, Hashable {
    public let slug: String
    public let report: RuntimeCoverageReport

    public init(slug: String, report: RuntimeCoverageReport) {
        self.slug = slug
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
        coverageRuntimesDirectory: URL
    ) async throws -> CoverageCollectionResult {
        var missingRuntimes = missingRuntimeLabels
        var warnings: [String] = []
        var runtimeSummaries: [RuntimeCoverageSummary] = []
        var perRuntimeArtifacts: [PerRuntimeCoverageArtifact] = []
        var collectedArchives: [[String: [LineCoverage]]] = []
        var combinedTargetMembership: [String: Set<String>] = [:]

        for input in inputs {
            guard let xcresultPath = input.xcresultPath else {
                missingRuntimes.append(input.runtimeName)
                warnings.append("Coverage unavailable for \(input.runtimeName): no xcresult bundle was produced.")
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

            let availability: XCResultContentAvailability
            do {
                availability = try await merger.contentAvailability(xcresultPath: xcresultPath)
            } catch {
                missingRuntimes.append(input.runtimeName)
                warnings.append("Failed to inspect coverage availability for \(input.runtimeName): \(error)")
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

            guard availability.hasCoverage else {
                missingRuntimes.append(input.runtimeName)
                warnings.append("Coverage data is missing in xcresult for \(input.runtimeName) (hasCoverage: false).")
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

            let archive = try await loadArchive(xcresultPath: xcresultPath)
            let targetMembership = await loadTargetMembershipBestEffort(xcresultPath: xcresultPath)

            for (path, targets) in targetMembership {
                combinedTargetMembership[path, default: []].formUnion(targets)
            }
            collectedArchives.append(archive)

            let built = Self.buildFilesAndTargets(
                from: archive,
                targetMembership: targetMembership
            )
            let runtimeReport = RuntimeCoverageReport(
                runtimeVersion: input.runtimeVersion,
                runtimeName: input.runtimeName,
                targets: built.targets,
                files: built.files
            )
            let reportURL = coverageRuntimesDirectory.appendingPathComponent("\(input.slug).json")
            perRuntimeArtifacts.append(PerRuntimeCoverageArtifact(slug: input.slug, report: runtimeReport))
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
        let isPartial = !deduplicatedMissing.isEmpty
        if isPartial {
            warnings.append(
                "Combined code coverage is partial; missing coverage for: \(deduplicatedMissing.joined(separator: ", "))."
            )
        }

        let combined = CombinedCoverageReport(
            isPartial: isPartial,
            missingRuntimes: deduplicatedMissing,
            runtimes: runtimeSummaries,
            targets: combinedBuilt.targets,
            files: combinedBuilt.files
        )

        return CoverageCollectionResult(
            combined: combined,
            perRuntimeReports: perRuntimeArtifacts,
            warnings: warnings
        )
    }

    // MARK: - xccov Process Calls

    private func loadArchive(xcresultPath: String) async throws -> [String: [LineCoverage]] {
        let args = XcodebuildCommandBuilder.xccovArchiveJSONArguments(xcresultPath: xcresultPath)
        let output = try await processRunner.run(executable: xcrunPath, arguments: args)
        guard output.exitCode == 0 else {
            let reason = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CoverageCollectorError.toolFailed(reason.isEmpty ? fallback : reason)
        }
        return try Self.parseArchiveJSON(output.stdout)
    }

    private func loadTargetMembershipBestEffort(xcresultPath: String) async -> [String: Set<String>] {
        let args = XcodebuildCommandBuilder.xccovReportJSONArguments(xcresultPath: xcresultPath)
        guard let output = try? await processRunner.run(executable: xcrunPath, arguments: args),
              output.exitCode == 0
        else {
            return [:]
        }
        return (try? Self.parseTargetMembershipJSON(output.stdout)) ?? [:]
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
        for (rawPath, rawLines) in decoded {
            let canonicalPath = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            result[canonicalPath] = rawLines.map { raw in
                LineCoverage(
                    line: raw.line,
                    isExecutable: raw.isExecutable,
                    executionCount: raw.isExecutable ? (raw.executionCount ?? 0) : 0
                )
            }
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
        var mergedByFile: [String: [Int: LineCoverage]] = [:]

        for archive in archives {
            for (path, lines) in archive {
                var fileLines = mergedByFile[path] ?? [:]
                for entry in lines {
                    if let existing = fileLines[entry.line] {
                        let isExecutable = existing.isExecutable || entry.isExecutable
                        let count = isExecutable ? (existing.executionCount + entry.executionCount) : 0
                        fileLines[entry.line] = LineCoverage(
                            line: entry.line,
                            isExecutable: isExecutable,
                            executionCount: count
                        )
                    } else {
                        fileLines[entry.line] = entry
                    }
                }
                mergedByFile[path] = fileLines
            }
        }

        var result: [String: [LineCoverage]] = [:]
        result.reserveCapacity(mergedByFile.count)
        for (path, lineMap) in mergedByFile {
            result[path] = lineMap.values.sorted { $0.line < $1.line }
        }
        return result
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
