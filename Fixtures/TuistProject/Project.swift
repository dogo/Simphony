import ProjectDescription

let project = Project(
    name: "TuistFixture",
    packages: [
        .local(path: "../.."),
    ],
    settings: .settings(
        base: [
            "SWIFT_VERSION": "6.0",
            "SWIFT_STRICT_CONCURRENCY": "complete",
        ]
    ),
    targets: [
        .target(
            name: "TuistFixtureKit",
            destinations: .iOS,
            product: .framework,
            bundleId: "dev.simphony.TuistFixtureKit",
            deploymentTargets: .iOS("17.0"),
            sources: ["Sources/**"]
        ),
        .target(
            name: "TuistFixtureTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.simphony.TuistFixtureTests",
            deploymentTargets: .iOS("17.0"),
            sources: ["Tests/**"],
            dependencies: [
                .target(name: "TuistFixtureKit"),
                .package(product: "Simphony"),
            ]
        ),
    ]
)
