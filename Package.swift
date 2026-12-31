// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Gotoo",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GotooAI", targets: ["GotooAI"]),
        .library(name: "GotooCore", targets: ["GotooCore"]),
        .executable(name: "Gotoo", targets: ["Gotoo"]),
        .executable(name: "GotooDropletLauncher", targets: ["GotooDropletLauncher"]),
    ],
    targets: [
        .target(
            name: "GotooAI",
            path: "Sources/GotooAI",
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "GotooCore",
            dependencies: ["GotooAI"],
            path: "Sources/GotooCore",
            resources: [
                .process("Resources"),
                .copy("BuiltInPlugins"),
            ]
        ),
        .executableTarget(
            name: "Gotoo",
            dependencies: ["GotooCore", "GotooAI"],
            path: "Sources/GotooApp"
        ),
        .executableTarget(
            name: "GotooDropletLauncher",
            path: "Sources/GotooDropletLauncher"
        ),
        .testTarget(
            name: "GotooAITests",
            dependencies: ["GotooAI"],
            path: "Tests/GotooAITests"
        ),
        .testTarget(
            name: "GotooTests",
            dependencies: ["GotooCore", "GotooAI"],
            path: "Tests/GotooTests"
        ),
    ]
)
