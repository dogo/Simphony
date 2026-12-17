import Foundation

public struct CoberturaReportFormatter: Sendable {
    public init() {}

    public func format(
        _ report: CombinedCoverageReport,
        timestamp: Int = Int(Date().timeIntervalSince1970)
    ) -> String {
        let sourceRoot = Self.commonSourceRoot(for: report.files.map(\.path))

        // Assign each canonical file to a single primary package so Cobertura never
        // double-counts SPM files that appear in both a library target and an .xctest target.
        var filesByPackage: [String: [FileCoverage]] = [:]
        for file in report.files {
            let packageName = Self.primaryPackageName(for: file)
            filesByPackage[packageName, default: []].append(file)
        }

        let lineRate = Self.formatRate(covered: report.coveredLines, valid: report.executableLines)

        var lines: [String] = []
        lines.append(#"<?xml version="1.0" encoding="UTF-8"?>"#)
        lines.append(
            #"<coverage line-rate="\#(lineRate)" branch-rate="0.0" lines-covered="\#(report.coveredLines)" lines-valid="\#(report.executableLines)" branches-covered="0" branches-valid="0" complexity="0.0" version="0.2" timestamp="\#(timestamp)">"#
        )

        if let sourceRoot {
            lines.append("  <sources>")
            lines.append("    <source>\(Self.escapeXML(sourceRoot))</source>")
            lines.append("  </sources>")
        } else {
            lines.append("  <sources/>")
        }

        if filesByPackage.isEmpty {
            lines.append("  <packages/>")
        } else {
            lines.append("  <packages>")
            for packageName in filesByPackage.keys.sorted() {
                let packageFiles = (filesByPackage[packageName] ?? []).sorted { $0.path < $1.path }
                let pkgCovered = packageFiles.reduce(0) { $0 + $1.coveredLines }
                let pkgValid = packageFiles.reduce(0) { $0 + $1.executableLines }
                let pkgRate = Self.formatRate(covered: pkgCovered, valid: pkgValid)

                lines.append(
                    #"    <package name="\#(Self.escapeXML(packageName))" line-rate="\#(pkgRate)" branch-rate="0.0" complexity="0.0">"#
                )
                lines.append("      <classes>")
                for file in packageFiles {
                    let filename = Self.relativeFilename(for: file.path, sourceRoot: sourceRoot)
                    let className = Self.className(for: filename, packageName: packageName)
                    let fileRate = Self.formatRate(covered: file.coveredLines, valid: file.executableLines)

                    lines.append(
                        #"        <class name="\#(Self.escapeXML(className))" filename="\#(Self.escapeXML(filename))" line-rate="\#(fileRate)" branch-rate="0.0" complexity="0.0">"#
                    )
                    lines.append("          <methods/>")

                    let executableLines = file.lines.filter(\.isExecutable)
                    if executableLines.isEmpty {
                        lines.append("          <lines/>")
                    } else {
                        lines.append("          <lines>")
                        for line in executableLines {
                            lines.append(
                                #"            <line number="\#(line.line)" hits="\#(line.executionCount)" branch="false"/>"#
                            )
                        }
                        lines.append("          </lines>")
                    }
                    lines.append("        </class>")
                }
                lines.append("      </classes>")
                lines.append("    </package>")
            }
            lines.append("  </packages>")
        }

        lines.append("</coverage>")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func primaryPackageName(for file: FileCoverage) -> String {
        guard !file.targets.isEmpty else { return "default" }
        if file.targets.count == 1, let only = file.targets.first {
            return only
        }
        // Prefer non-test targets when a source file is statically linked into both a library and its test bundle.
        if let nonTest = file.targets.first(where: { target in
            !target.hasSuffix(".xctest") && !target.hasSuffix("Tests")
        }) {
            return nonTest
        }
        return file.targets[0]
    }

    private static func commonSourceRoot(for paths: [String]) -> String? {
        guard !paths.isEmpty else { return nil }
        let directoryComponents = paths.map { path -> [String] in
            URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.pathComponents
        }
        guard var prefix = directoryComponents.first else { return nil }
        for components in directoryComponents.dropFirst() {
            var matchCount = 0
            let limit = min(prefix.count, components.count)
            while matchCount < limit, prefix[matchCount] == components[matchCount] {
                matchCount += 1
            }
            prefix = Array(prefix.prefix(matchCount))
        }

        guard prefix.count > 1 else { return nil }
        return NSString.path(withComponents: prefix)
    }

    private static func relativeFilename(for path: String, sourceRoot: String?) -> String {
        guard let sourceRoot else { return path }
        let normalizedRoot = sourceRoot.hasSuffix("/") ? sourceRoot : sourceRoot + "/"
        if path.hasPrefix(normalizedRoot) {
            return String(path.dropFirst(normalizedRoot.count))
        }
        return path
    }

    private static func className(for filename: String, packageName: String) -> String {
        let base = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        return "\(packageName).\(base)"
    }

    private static func formatRate(covered: Int, valid: Int) -> String {
        guard valid > 0 else { return "0.0000" }
        return String(format: "%.4f", Double(covered) / Double(valid))
    }

    private static func escapeXML(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
