// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Gotoo",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GotooAI", targets: ["GotooAI"]),
        .library(name: "GotooCore", targets: ["GotooCore"]),
        .executable(name: "Gotoo", targets: ["Gotoo"]),
    ],
    targets: [
        .target(
            name: "GotooAI",
            path: "Sources/GotooAI",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "GotooCore",
            dependencies: ["GotooAI"],
            path: "Sources/GotooCore"
        ),
        .executableTarget(
            name: "Gotoo",
            dependencies: ["GotooCore", "GotooAI"],
            path: "Sources/GotooApp"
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
