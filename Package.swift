// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Simphony",
    platforms: [
        .iOS(.v15),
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
    ],
    targets: [
        .target(
            name: "SimphonyModel"
        ),
        .target(
            name: "Simphony",
            dependencies: ["SimphonyModel"]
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
