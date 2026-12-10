// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ToToDoDo",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ToToDoDo", targets: ["ToToDoDo"]),
    ],
    dependencies: [
        // 2.10.1, released 2026-10-25. Pinned exactly; bump deliberately.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .target(
            name: "Core",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(name: "MCPServer", dependencies: ["Core"]),
        .target(name: "AgentRunner", dependencies: ["Core", "MCPServer"]),
        .executableTarget(
            name: "ToToDoDo",
            dependencies: [
                "Core", "MCPServer", "AgentRunner",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(name: "CoreTests", dependencies: ["Core"]),
        .testTarget(name: "MCPServerTests", dependencies: ["MCPServer", "Core"]),
        .testTarget(name: "AgentRunnerTests", dependencies: ["AgentRunner", "Core", "MCPServer"]),
    ]
)
