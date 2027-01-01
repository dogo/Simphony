import Foundation
import SimphonyModel

public enum XcodebuildCommandBuilder {
    public static func runtimeSlug(for version: OSVersion) -> String {
        if version.patch == 0 {
            return "ios-\(version.major).\(version.minor)"
        }
        return "ios-\(version.major).\(version.minor).\(version.patch)"
    }

    public static func containerArguments(for container: ProjectContainer) -> [String] {
        switch container {
        case let .project(path):
            ["-project", path]
        case let .workspace(path):
            ["-workspace", path]
        case let .package(path):
            ["-workspace", SwiftPackageInspector.normalizePackageDirectory(path)]
        }
    }

    public static func buildForTestingArguments(
        container: ProjectContainer,
        scheme: String,
        configuration: String,
        derivedDataPath: String,
        destinationUDID: String,
        enableCodeCoverage: Bool = false,
        clonedSourcePackagesDirPath: String? = nil
    ) -> [String] {
        var args = ["build-for-testing"]
            + containerArguments(for: container)
            + [
                "-scheme", scheme,
                "-configuration", configuration,
                "-derivedDataPath", derivedDataPath,
                "-destination", "id=\(destinationUDID)",
            ]
        if let clonedSourcePackagesDirPath {
            args.append(contentsOf: ["-clonedSourcePackagesDirPath", clonedSourcePackagesDirPath])
        }
        if enableCodeCoverage {
            args.append(contentsOf: ["-enableCodeCoverage", "YES"])
        }
        return args
    }

    public static func enumerateTestsArguments(
        container: ProjectContainer,
        scheme: String,
        configuration: String,
        derivedDataPath: String,
        destinationUDID: String,
        outputPath: String,
        clonedSourcePackagesDirPath: String? = nil
    ) -> [String] {
        var args = [
            "test-without-building",
            "-enumerate-tests",
            "-test-enumeration-format", "json",
            "-test-enumeration-style", "flat",
            "-test-enumeration-output-path", outputPath,
        ]
            + containerArguments(for: container)
            + [
                "-scheme", scheme,
                "-configuration", configuration,
                "-derivedDataPath", derivedDataPath,
                "-destination", "id=\(destinationUDID)",
            ]
        if let clonedSourcePackagesDirPath {
            // Packages were already cloned there by build-for-testing: reuse them without fetching from the remote.
            args.append(contentsOf: ["-clonedSourcePackagesDirPath", clonedSourcePackagesDirPath, "-skipPackageUpdates"])
        }
        return args
    }

    public static func testWithoutBuildingArguments(
        container: ProjectContainer,
        scheme: String,
        configuration: String,
        derivedDataPath: String,
        destinationUDID: String,
        onlyTestingResponseFile: String,
        resultBundlePath: String,
        enableCodeCoverage: Bool = false,
        clonedSourcePackagesDirPath: String? = nil
    ) -> [String] {
        var args = ["test-without-building"]
            + containerArguments(for: container)
            + [
                "-scheme", scheme,
                "-configuration", configuration,
                "-derivedDataPath", derivedDataPath,
                "-destination", "id=\(destinationUDID)",
                "-only-testing", "@\(onlyTestingResponseFile)",
                "-resultBundlePath", resultBundlePath,
            ]
        if let clonedSourcePackagesDirPath {
            // Packages were already cloned there by build-for-testing: reuse them without fetching from the remote.
            args.append(contentsOf: ["-clonedSourcePackagesDirPath", clonedSourcePackagesDirPath, "-skipPackageUpdates"])
        }
        if enableCodeCoverage {
            args.append(contentsOf: ["-enableCodeCoverage", "YES"])
        }
        return args
    }

    public static func xcresultMergeArguments(
        inputPaths: [String],
        outputPath: String
    ) -> [String] {
        ["xcresulttool", "merge"] + inputPaths + ["--output-path", outputPath]
    }

    public static func xcresultContentAvailabilityArguments(
        xcresultPath: String
    ) -> [String] {
        ["xcresulttool", "get", "content-availability", "--path", xcresultPath]
    }

    public static func xccovArchiveJSONArguments(
        xcresultPath: String
    ) -> [String] {
        ["xccov", "view", "--archive", "--json", xcresultPath]
    }

    public static func xccovReportJSONArguments(
        xcresultPath: String
    ) -> [String] {
        ["xccov", "view", "--report", "--json", xcresultPath]
    }
}
