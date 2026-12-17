// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgyMCP",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "mcp-spike", targets: ["mcp-spike"])
    ],
    targets: [
        .executableTarget(
            name: "mcp-spike",
            path: "Sources/mcp-spike",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText"),
                .linkedFramework("ImageIO"),
                .linkedFramework("Security"),
            ]
        )
    ]
)
