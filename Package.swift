// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "apple-system-mcp",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "SystemMCPCore"),
        .executableTarget(
            name: "apple-system-mcp",
            dependencies: ["SystemMCPCore"],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Resources/Info.plist",
                ])
            ]
        ),
        .testTarget(name: "SystemMCPCoreTests", dependencies: ["SystemMCPCore"]),
    ]
)
