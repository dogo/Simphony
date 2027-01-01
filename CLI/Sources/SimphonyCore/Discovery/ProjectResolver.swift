import Foundation
import PathKit
import XcodeProj

public enum ProjectContainer: Sendable, Hashable {
    case project(String)
    case workspace(String)
    case package(String)

    public var path: String {
        switch self {
        case let .project(path), let .workspace(path), let .package(path):
            path
        }
    }
}

public struct ResolvedTestTarget: Sendable, Hashable {
    public let name: String
    public let projectPath: String
    public let sourceFiles: [String]

    public init(name: String, projectPath: String, sourceFiles: [String]) {
        self.name = name
        self.projectPath = projectPath
        self.sourceFiles = sourceFiles
    }
}

public struct ResolvedProject: Sendable, Hashable {
    public let container: ProjectContainer
    public let scheme: String
    public let testTargets: [ResolvedTestTarget]
    public let diagnostics: [DiscoveryDiagnostic]

    public init(
        container: ProjectContainer,
        scheme: String,
        testTargets: [ResolvedTestTarget],
        diagnostics: [DiscoveryDiagnostic]
    ) {
        self.container = container
        self.scheme = scheme
        self.testTargets = testTargets
        self.diagnostics = diagnostics
    }
}

public struct ProjectResolver: Sendable {
    private let packageInspector: SwiftPackageInspector

    public init(packageInspector: SwiftPackageInspector = SwiftPackageInspector()) {
        self.packageInspector = packageInspector
    }

    public func resolve(container: ProjectContainer, scheme schemeName: String) throws -> ResolvedProject {
        if case let .package(packagePath) = container {
            return try resolvePackage(packagePath: packagePath, scheme: schemeName)
        }

        let fileManager = FileManager.default
        let standardizedContainerPath = URL(fileURLWithPath: container.path).standardizedFileURL.path
        guard fileManager.fileExists(atPath: standardizedContainerPath) else {
            throw DiscoveryError.containerNotFound(standardizedContainerPath)
        }

        let normalizedContainer: ProjectContainer = switch container {
        case .project: .project(standardizedContainerPath)
        case .workspace: .workspace(standardizedContainerPath)
        case .package: .package(standardizedContainerPath)
        }

        let projectPaths = try discoverProjectPaths(for: normalizedContainer)
        let (scheme, schemeContainerPath) = try loadScheme(
            named: schemeName,
            container: normalizedContainer,
            projectPaths: projectPaths
        )

        var diagnostics: [DiscoveryDiagnostic] = []
        let targetRefs = try extractTestableTargets(
            from: scheme,
            schemeContainerPath: schemeContainerPath,
            container: normalizedContainer,
            diagnostics: &diagnostics
        )

        guard !targetRefs.isEmpty else {
            throw DiscoveryError.noTestTargetsFound(scheme: schemeName)
        }

        var loadedProjects: [String: XcodeProj] = [:]
        var resolvedTargets: [ResolvedTestTarget] = []
        var seenTargetKeys: Set<String> = []

        for ref in targetRefs {
            let projectPath = resolveProjectPath(
                referencedContainer: ref.referencedContainer,
                schemeContainerPath: schemeContainerPath,
                container: normalizedContainer,
                knownProjectPaths: projectPaths
            )

            guard let projectPath, fileManager.fileExists(atPath: projectPath) else {
                diagnostics.append(
                    DiscoveryDiagnostic(
                        severity: .error,
                        code: .missingTestTarget,
                        message: "Could not locate Xcode project '\(ref.referencedContainer)' for test target '\(ref.targetName)'."
                    )
                )
                continue
            }

            let targetKey = "\(projectPath)::\(ref.targetName)"
            guard seenTargetKeys.insert(targetKey).inserted else {
                continue
            }

            let xcodeProj: XcodeProj
            if let cached = loadedProjects[projectPath] {
                xcodeProj = cached
            } else {
                xcodeProj = try XcodeProj(path: Path(projectPath))
                loadedProjects[projectPath] = xcodeProj
            }

            guard let nativeTarget = xcodeProj.pbxproj.nativeTargets.first(where: { $0.name == ref.targetName }) else {
                diagnostics.append(
                    DiscoveryDiagnostic(
                        severity: .error,
                        code: .missingTestTarget,
                        message: "Test target '\(ref.targetName)' not found in '\(projectPath)'."
                    )
                )
                continue
            }

            let sourceFiles = try resolveSwiftSourceFiles(
                for: nativeTarget,
                in: xcodeProj,
                projectPath: projectPath,
                diagnostics: &diagnostics
            )

            resolvedTargets.append(
                ResolvedTestTarget(
                    name: nativeTarget.name,
                    projectPath: projectPath,
                    sourceFiles: sourceFiles
                )
            )
        }

        return ResolvedProject(
            container: normalizedContainer,
            scheme: schemeName,
            testTargets: resolvedTargets.sorted { $0.name < $1.name },
            diagnostics: diagnostics
        )
    }

    // MARK: - Swift Package Discovery

    private func resolvePackage(
        packagePath: String,
        scheme schemeName: String
    ) throws -> ResolvedProject {
        let description = try packageInspector.inspect(packagePath: packagePath)
        let packageDir = SwiftPackageInspector.resolveStandardizedPackageDirectory(packagePath)
        let manifestPath = SwiftPackageInspector.manifestPath(in: packageDir)
        let normalizedContainer = ProjectContainer.package(packageDir)
        let testTargetsByName = Dictionary(uniqueKeysWithValues: description.testTargets.map { ($0.name, $0) })

        var diagnostics: [DiscoveryDiagnostic] = []
        let selectedTargets: [SwiftPackageTarget]

        let swiftpmXcodePath = URL(fileURLWithPath: packageDir)
            .appendingPathComponent(".swiftpm/xcode", isDirectory: true)
            .path
        let (found, searchedSchemePaths) = try findScheme(named: schemeName, in: [swiftpmXcodePath])

        if let explicitScheme = found?.scheme {
            let targetRefs = try extractTestableTargets(
                from: explicitScheme,
                schemeContainerPath: swiftpmXcodePath,
                container: normalizedContainer,
                diagnostics: &diagnostics
            )

            guard !targetRefs.isEmpty else {
                throw DiscoveryError.noTestTargetsFound(scheme: schemeName)
            }

            var resolved: [SwiftPackageTarget] = []
            var seenNames: Set<String> = []
            for ref in targetRefs {
                guard seenNames.insert(ref.targetName).inserted else {
                    continue
                }
                if let target = testTargetsByName[ref.targetName] {
                    resolved.append(target)
                } else {
                    diagnostics.append(
                        DiscoveryDiagnostic(
                            severity: .error,
                            code: .missingTestTarget,
                            message: "Test target '\(ref.targetName)' not found in Swift package '\(description.name)'."
                        )
                    )
                }
            }
            selectedTargets = resolved
        } else if schemeName == description.defaultTestableSchemeName {
            guard !description.testTargets.isEmpty else {
                throw DiscoveryError.noTestTargetsFound(scheme: schemeName)
            }
            selectedTargets = description.testTargets
        } else {
            let searched = searchedSchemePaths + [
                "auto-generated package scheme '\(description.defaultTestableSchemeName)'",
            ]
            throw DiscoveryError.schemeNotFound(scheme: schemeName, searchedPaths: searched)
        }

        let resolvedTargets = selectedTargets.map { target in
            let sourceFiles = resolvePackageSwiftSourceFiles(
                for: target,
                packageDir: packageDir,
                diagnostics: &diagnostics
            )
            return ResolvedTestTarget(
                name: target.name,
                projectPath: manifestPath,
                sourceFiles: sourceFiles
            )
        }

        return ResolvedProject(
            container: normalizedContainer,
            scheme: schemeName,
            testTargets: resolvedTargets.sorted { $0.name < $1.name },
            diagnostics: diagnostics
        )
    }

    private func resolvePackageSwiftSourceFiles(
        for target: SwiftPackageTarget,
        packageDir: String,
        diagnostics: inout [DiscoveryDiagnostic]
    ) -> [String] {
        let fileManager = FileManager.default
        let targetDirURL = URL(fileURLWithPath: packageDir, isDirectory: true)
            .appendingPathComponent(target.path, isDirectory: true)
        var collected: Set<String> = []

        for source in target.sources where source.hasSuffix(".swift") {
            let fullPath = targetDirURL.appendingPathComponent(source).standardizedFileURL.path
            if fileManager.fileExists(atPath: fullPath) {
                collected.insert(fullPath)
            } else {
                diagnostics.append(
                    DiscoveryDiagnostic(
                        severity: .warning,
                        code: .unresolvedSourceFile,
                        message: "Source file '\(fullPath)' referenced by package test target '\(target.name)' does not exist on disk."
                    )
                )
            }
        }

        return collected.sorted()
    }

    // MARK: - Workspace & Project Discovery

    private func discoverProjectPaths(for container: ProjectContainer) throws -> [String] {
        switch container {
        case let .project(path):
            return [path]
        case let .package(path):
            return [path]
        case let .workspace(workspacePath):
            let workspace = try XCWorkspace(path: Path(workspacePath))
            let workspaceDir = URL(fileURLWithPath: workspacePath).deletingLastPathComponent()
            var discovered: [String] = []
            collectWorkspaceProjects(
                elements: workspace.data.children,
                currentBaseDir: workspaceDir,
                workspaceDir: workspaceDir,
                into: &discovered
            )
            var unique: [String] = []
            for path in discovered where !unique.contains(path) {
                unique.append(path)
            }
            return unique
        }
    }

    private func collectWorkspaceProjects(
        elements: [XCWorkspaceDataElement],
        currentBaseDir: URL,
        workspaceDir: URL,
        into results: inout [String]
    ) {
        for element in elements {
            switch element {
            case let .file(fileRef):
                if let resolved = resolveWorkspaceLocation(
                    fileRef.location,
                    currentBaseDir: currentBaseDir,
                    workspaceDir: workspaceDir
                ), resolved.pathExtension == "xcodeproj" {
                    results.append(resolved.standardizedFileURL.path)
                }
            case let .group(group), let .fileSystemSynchronizedGroup(group):
                let nextBase = resolveWorkspaceLocation(
                    group.location,
                    currentBaseDir: currentBaseDir,
                    workspaceDir: workspaceDir
                ) ?? currentBaseDir
                collectWorkspaceProjects(
                    elements: group.children,
                    currentBaseDir: nextBase,
                    workspaceDir: workspaceDir,
                    into: &results
                )
            }
        }
    }

    private func resolveWorkspaceLocation(
        _ location: XCWorkspaceDataElementLocationType,
        currentBaseDir: URL,
        workspaceDir: URL
    ) -> URL? {
        switch location {
        case let .absolute(path):
            URL(fileURLWithPath: path)
        case let .group(path):
            path.isEmpty ? currentBaseDir : currentBaseDir.appendingPathComponent(path)
        case let .container(path):
            path.isEmpty ? workspaceDir : workspaceDir.appendingPathComponent(path)
        case let .current(path):
            path.isEmpty ? workspaceDir : workspaceDir.appendingPathComponent(path)
        case .developer, .other:
            nil
        }
    }

    // MARK: - Scheme Loading

    private func loadScheme(
        named schemeName: String,
        container: ProjectContainer,
        projectPaths: [String]
    ) throws -> (XCScheme, String) {
        var searchContainers: [String] = []
        if case let .workspace(workspacePath) = container {
            searchContainers.append(workspacePath)
        }
        for projectPath in projectPaths where !searchContainers.contains(projectPath) {
            searchContainers.append(projectPath)
        }

        let (found, searchedPaths) = try findScheme(named: schemeName, in: searchContainers)
        guard let found else {
            throw DiscoveryError.schemeNotFound(scheme: schemeName, searchedPaths: searchedPaths)
        }
        return found
    }

    private func findScheme(
        named schemeName: String,
        in searchContainers: [String]
    ) throws -> (found: (scheme: XCScheme, containerPath: String)?, searchedPaths: [String]) {
        let fileManager = FileManager.default
        var searchedPaths: [String] = []

        for containerPath in searchContainers {
            let sharedSchemePath = URL(fileURLWithPath: containerPath)
                .appendingPathComponent("xcshareddata/xcschemes/\(schemeName).xcscheme")
                .path
            searchedPaths.append(sharedSchemePath)
            if fileManager.fileExists(atPath: sharedSchemePath) {
                return try ((XCScheme(pathString: sharedSchemePath), containerPath), searchedPaths)
            }
        }

        for containerPath in searchContainers {
            let userDataURL = URL(fileURLWithPath: containerPath).appendingPathComponent("xcuserdata")
            guard let userDirs = try? fileManager.contentsOfDirectory(
                at: userDataURL,
                includingPropertiesForKeys: nil
            ) else {
                continue
            }
            for userDir in userDirs where userDir.pathExtension == "xcuserdatad" {
                let userSchemePath = userDir
                    .appendingPathComponent("xcschemes/\(schemeName).xcscheme")
                    .path
                searchedPaths.append(userSchemePath)
                if fileManager.fileExists(atPath: userSchemePath) {
                    return try ((XCScheme(pathString: userSchemePath), containerPath), searchedPaths)
                }
            }
        }

        return (nil, searchedPaths)
    }

    // MARK: - Testable Targets & Test Plans

    private struct TargetReference {
        let targetName: String
        let referencedContainer: String
    }

    private func extractTestableTargets(
        from scheme: XCScheme,
        schemeContainerPath: String,
        container: ProjectContainer,
        diagnostics: inout [DiscoveryDiagnostic]
    ) throws -> [TargetReference] {
        guard let testAction = scheme.testAction else {
            return []
        }

        if let testPlans = testAction.testPlans, !testPlans.isEmpty {
            let selectedPlan = testPlans.first(where: { $0.default }) ?? testPlans[0]
            if let planTargets = resolveTestPlanTargets(
                reference: selectedPlan.reference,
                schemeContainerPath: schemeContainerPath,
                container: container,
                diagnostics: &diagnostics
            ) {
                return planTargets
            }
        }

        return testAction.testables
            .filter { !$0.skipped }
            .map { testable in
                TargetReference(
                    targetName: testable.buildableReference.blueprintName,
                    referencedContainer: testable.buildableReference.referencedContainer
                )
            }
    }

    private struct XCTestPlanDocument: Decodable {
        struct TestTargetEntry: Decodable {
            struct TargetRef: Decodable {
                let containerPath: String
                let name: String
            }

            let enabled: Bool?
            let target: TargetRef
        }

        let testTargets: [TestTargetEntry]
    }

    private func resolveTestPlanTargets(
        reference: String,
        schemeContainerPath: String,
        container: ProjectContainer,
        diagnostics: inout [DiscoveryDiagnostic]
    ) -> [TargetReference]? {
        let stripped: String = if reference.hasPrefix("container:") {
            String(reference.dropFirst("container:".count))
        } else {
            reference
        }

        let candidateDirs: [URL] = switch container {
        case let .package(packageDir):
            [
                URL(fileURLWithPath: packageDir, isDirectory: true),
                URL(fileURLWithPath: schemeContainerPath, isDirectory: true),
                URL(fileURLWithPath: schemeContainerPath).deletingLastPathComponent(),
            ]
        case .project, .workspace:
            [
                URL(fileURLWithPath: schemeContainerPath).deletingLastPathComponent(),
                URL(fileURLWithPath: container.path).deletingLastPathComponent(),
            ]
        }

        for dir in candidateDirs {
            let planURL = dir.appendingPathComponent(stripped).standardizedFileURL
            if FileManager.default.fileExists(atPath: planURL.path) {
                do {
                    let data = try Data(contentsOf: planURL)
                    let decoded = try JSONDecoder().decode(XCTestPlanDocument.self, from: data)
                    return decoded.testTargets
                        .filter { $0.enabled ?? true }
                        .map {
                            TargetReference(
                                targetName: $0.target.name,
                                referencedContainer: $0.target.containerPath
                            )
                        }
                } catch {
                    diagnostics.append(
                        DiscoveryDiagnostic(
                            severity: .warning,
                            code: .unsupportedTestPlan,
                            message: "Could not parse test plan '\(planURL.path)': \(error.localizedDescription)"
                        )
                    )
                    return nil
                }
            }
        }

        diagnostics.append(
            DiscoveryDiagnostic(
                severity: .warning,
                code: .unsupportedTestPlan,
                message: "Could not locate test plan referenced as '\(reference)'."
            )
        )
        return nil
    }

    private func resolveProjectPath(
        referencedContainer: String,
        schemeContainerPath: String,
        container: ProjectContainer,
        knownProjectPaths: [String]
    ) -> String? {
        let relativePath: String = if referencedContainer.hasPrefix("container:") {
            String(referencedContainer.dropFirst("container:".count))
        } else {
            referencedContainer
        }

        if relativePath.hasPrefix("/") {
            return URL(fileURLWithPath: relativePath).standardizedFileURL.path
        }

        let baseDirs = [
            URL(fileURLWithPath: schemeContainerPath).deletingLastPathComponent(),
            URL(fileURLWithPath: container.path).deletingLastPathComponent(),
        ]

        for baseDir in baseDirs {
            let candidate = baseDir.appendingPathComponent(relativePath).standardizedFileURL.path
            if FileManager.default.fileExists(atPath: candidate) {
                return candidate
            }
        }

        let projectFileName = URL(fileURLWithPath: relativePath).lastPathComponent
        if let matched = knownProjectPaths.first(where: {
            URL(fileURLWithPath: $0).lastPathComponent == projectFileName
        }) {
            return matched
        }

        return nil
    }

    // MARK: - Target Source Files

    private func resolveSwiftSourceFiles(
        for target: PBXNativeTarget,
        in xcodeProj: XcodeProj,
        projectPath: String,
        diagnostics: inout [DiscoveryDiagnostic]
    ) throws -> [String] {
        let sourceRoot = Path(projectPath).parent()
        let fileManager = FileManager.default
        var collected: Set<String> = []

        if let sourcesPhase = try target.sourcesBuildPhase(), let buildFiles = sourcesPhase.files {
            for buildFile in buildFiles {
                guard let fileElement = buildFile.file else {
                    continue
                }
                if let fullPath = try fileElement.fullPath(sourceRoot: sourceRoot) {
                    let standardized = URL(fileURLWithPath: fullPath.string).standardizedFileURL.path
                    guard standardized.hasSuffix(".swift") else {
                        continue
                    }
                    if fileManager.fileExists(atPath: standardized) {
                        collected.insert(standardized)
                    } else {
                        diagnostics.append(
                            DiscoveryDiagnostic(
                                severity: .warning,
                                code: .unresolvedSourceFile,
                                message: "Source file '\(standardized)' referenced by target '\(target.name)' does not exist on disk."
                            )
                        )
                    }
                } else {
                    let display = fileElement.path ?? fileElement.name ?? "<unnamed>"
                    diagnostics.append(
                        DiscoveryDiagnostic(
                            severity: .warning,
                            code: .unresolvedSourceFile,
                            message: "Could not resolve full path for '\(display)' in target '\(target.name)'."
                        )
                    )
                }
            }
        }

        let targetSyncGroups = target.fileSystemSynchronizedGroups ?? []
        let targetSyncGroupIDs = Set(targetSyncGroups.map(ObjectIdentifier.init))

        for syncGroup in targetSyncGroups {
            guard let groupFullPath = try syncGroup.fullPath(sourceRoot: sourceRoot) else {
                diagnostics.append(
                    DiscoveryDiagnostic(
                        severity: .warning,
                        code: .unresolvedSourceFile,
                        message: "Could not resolve synchronized group '\(syncGroup.path ?? syncGroup.name ?? "<unnamed>")' for target '\(target.name)'."
                    )
                )
                continue
            }

            let excludedRelativePaths = Set(
                (syncGroup.exceptions ?? [])
                    .compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet }
                    .filter { $0.target === target }
                    .flatMap { $0.membershipExceptions ?? [] }
            )

            let groupURL = URL(fileURLWithPath: groupFullPath.string).standardizedFileURL
            if fileManager.fileExists(atPath: groupURL.path) {
                let swiftFiles = enumerateSwiftFiles(in: groupURL)
                for fileURL in swiftFiles {
                    let relativePath = relativePath(of: fileURL, from: groupURL)
                    if !isExcluded(relativePath: relativePath, excludedSet: excludedRelativePaths) {
                        collected.insert(fileURL.standardizedFileURL.path)
                    }
                }
            } else {
                diagnostics.append(
                    DiscoveryDiagnostic(
                        severity: .warning,
                        code: .unresolvedSourceFile,
                        message: "Synchronized group directory '\(groupURL.path)' for target '\(target.name)' does not exist on disk."
                    )
                )
            }
        }

        for syncGroup in xcodeProj.pbxproj.fileSystemSynchronizedRootGroups where !targetSyncGroupIDs.contains(ObjectIdentifier(syncGroup)) {
            let includedRelativePaths = (syncGroup.exceptions ?? [])
                .compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet }
                .filter { $0.target === target }
                .flatMap { $0.membershipExceptions ?? [] }

            guard !includedRelativePaths.isEmpty,
                  let groupFullPath = try syncGroup.fullPath(sourceRoot: sourceRoot)
            else {
                continue
            }

            let groupURL = URL(fileURLWithPath: groupFullPath.string).standardizedFileURL
            for relative in includedRelativePaths where relative.hasSuffix(".swift") {
                let candidate = groupURL.appendingPathComponent(relative).standardizedFileURL.path
                if fileManager.fileExists(atPath: candidate) {
                    collected.insert(candidate)
                } else {
                    diagnostics.append(
                        DiscoveryDiagnostic(
                            severity: .warning,
                            code: .unresolvedSourceFile,
                            message: "Synchronized membership exception '\(candidate)' for target '\(target.name)' does not exist on disk."
                        )
                    )
                }
            }
        }

        return collected.sorted()
    }

    private func enumerateSwiftFiles(in directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var files: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            files.append(url)
        }
        return files
    }

    private func relativePath(of fileURL: URL, from baseURL: URL) -> String {
        let basePath = baseURL.standardizedFileURL.path
        let filePath = fileURL.standardizedFileURL.path
        if filePath.hasPrefix(basePath + "/") {
            return String(filePath.dropFirst(basePath.count + 1))
        }
        return fileURL.lastPathComponent
    }

    private func isExcluded(relativePath: String, excludedSet: Set<String>) -> Bool {
        if excludedSet.contains(relativePath) {
            return true
        }
        return excludedSet.contains { relativePath.hasPrefix($0 + "/") }
    }
}
