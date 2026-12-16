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
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", "600.0.0" ..< "605.0.0"),
        .package(url: "https://github.com/tuist/XcodeProj.git", from: "9.9.0"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.4.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.0"),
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
            dependencies: [
                "SimphonyModel",
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "XcodeProj", package: "XcodeProj"),
                .product(name: "Yams", package: "Yams"),
            ]
        ),
        .executableTarget(
            name: "SimphonyCLI",
            dependencies: [
                "SimphonyCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "SimphonyModelTests",
            dependencies: ["SimphonyModel"]
        ),
        .testTarget(
            name: "SimphonyTests",
            dependencies: ["Simphony"]
        ),
        .testTarget(
            name: "SimphonyCoreTests",
            dependencies: ["SimphonyCore", "SimphonyModel"]
        ),
        .testTarget(
            name: "SimphonyCLITests",
            dependencies: ["SimphonyCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
