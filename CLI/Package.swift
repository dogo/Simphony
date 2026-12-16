// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "SimphonyCLI",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(
            name: "simphony",
            targets: ["SimphonyCLI"]
        ),
    ],
    dependencies: [
        .package(path: ".."),
        .package(url: "https://github.com/swiftlang/swift-syntax.git", "600.0.0" ..< "605.0.0"),
        .package(url: "https://github.com/tuist/XcodeProj.git", from: "9.9.0"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.4.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.0"),
    ],
    targets: [
        .target(
            name: "SimphonyCore",
            dependencies: [
                .product(name: "SimphonyModel", package: "simphony"),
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
            name: "SimphonyCoreTests",
            dependencies: [
                "SimphonyCore",
                .product(name: "SimphonyModel", package: "simphony"),
            ]
        ),
        .testTarget(
            name: "SimphonyCLITests",
            dependencies: ["SimphonyCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
