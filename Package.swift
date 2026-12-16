// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Simphony",
    platforms: [
        .iOS(.v16),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "Simphony",
            targets: ["Simphony"]
        ),
        .library(
            name: "SimphonyModel",
            targets: ["SimphonyModel"]
        ),
        .executable(
            name: "simphony",
            targets: ["SimphonyCLI"]
        ),
    ],
    targets: [
        .target(
            name: "SimphonyModel"
        ),
        .target(
            name: "Simphony",
            dependencies: ["SimphonyModel"]
        ),
        .target(
            name: "SimphonyCore",
            dependencies: ["SimphonyModel"]
        ),
        .executableTarget(
            name: "SimphonyCLI",
            dependencies: ["SimphonyCore"]
        ),
        .testTarget(
            name: "SimphonyModelTests",
            dependencies: ["SimphonyModel"]
        ),
        .testTarget(
            name: "SimphonyTests",
            dependencies: ["Simphony"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
