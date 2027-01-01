// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "SwiftPackageFixture",
    platforms: [
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "SwiftPackageFixture",
            targets: ["SwiftPackageFixture"]
        ),
    ],
    dependencies: [
        .package(path: "../.."),
    ],
    targets: [
        .target(
            name: "SwiftPackageFixture"
        ),
        .testTarget(
            name: "SwiftPackageFixtureTests",
            dependencies: [
                "SwiftPackageFixture",
                .product(name: "Simphony", package: "simphony"),
            ]
        ),
        .testTarget(
            name: "SwiftPackageFixtureExtraTests",
            dependencies: [
                "SwiftPackageFixture",
                .product(name: "Simphony", package: "simphony"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
