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
        }
    }

    public static func buildForTestingArguments(
        container: ProjectContainer,
        scheme: String,
        configuration: String,
        derivedDataPath: String,
        destinationUDID: String
    ) -> [String] {
        ["build-for-testing"]
            + containerArguments(for: container)
            + [
                "-scheme", scheme,
                "-configuration", configuration,
                "-derivedDataPath", derivedDataPath,
                "-destination", "id=\(destinationUDID)",
            ]
    }

    public static func enumerateTestsArguments(
        container: ProjectContainer,
        scheme: String,
        configuration: String,
        derivedDataPath: String,
        destinationUDID: String,
        outputPath: String
    ) -> [String] {
        [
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
    }

    public static func testWithoutBuildingArguments(
        container: ProjectContainer,
        scheme: String,
        configuration: String,
        derivedDataPath: String,
        destinationUDID: String,
        onlyTestingResponseFile: String,
        resultBundlePath: String
    ) -> [String] {
        ["test-without-building"]
            + containerArguments(for: container)
            + [
                "-scheme", scheme,
                "-configuration", configuration,
                "-derivedDataPath", derivedDataPath,
                "-destination", "id=\(destinationUDID)",
                "-only-testing", "@\(onlyTestingResponseFile)",
                "-resultBundlePath", resultBundlePath,
            ]
    }
}
