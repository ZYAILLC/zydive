// swift-tools-version: 6.2
// Local package with everything except the app shell.
//
// Dependency direction (never reversed):
//   App -> AgentHost -> Providers -> AppCore
//   App -> MacBridge -> LegacyCapture -> AppCore
//   MacBridge -> AppCore
// Providers and MacBridge never import each other. AppCore imports Foundation only.
// Bench (the developer bench tool) may use all of them and TestSupport; nothing
// imports Bench but its command-line target and tests.
// scripts/check_source.py enforces the import rules on top of the declared
// dependencies below.
import PackageDescription

/// Swift 6 language mode (complete concurrency checking) with warnings as errors.
let strict: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .treatAllWarnings(as: .error),
]

/// Code carried over unchanged from Freefall keeps its original Swift 5 mode.
let legacy: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
]

let package = Package(
    name: "ZyKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "AppCore", targets: ["AppCore"]),
        .library(name: "MacBridge", targets: ["MacBridge"]),
        .library(name: "Providers", targets: ["Providers"]),
        .library(name: "AgentHost", targets: ["AgentHost"]),
        // Developer tool: calibration, acceptance tasks and speed for one model.
        .executable(name: "zydive-bench", targets: ["BenchTool"]),
    ],
    targets: [
        // Commands, task loop, safety, instant commands, data. Foundation only.
        .target(
            name: "AppCore",
            exclude: ["Resources/.gitkeep"],
            resources: [.copy("Resources")],
            swiftSettings: strict
        ),

        // Capture and masking code carried over from Freefall as-is (Swift 5 mode).
        // Only MacBridge wraps it; nothing else imports it.
        .target(
            name: "LegacyCapture",
            dependencies: ["AppCore"],
            swiftSettings: legacy,
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
            ]
        ),

        // Screen capture, UI elements, input, masking, hot keys, audio, overlay.
        .target(
            name: "MacBridge",
            dependencies: ["AppCore", "LegacyCapture"],
            swiftSettings: strict,
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("Speech"),
                .linkedFramework("ServiceManagement"),
            ]
        ),

        // Model protocols, sign-in, vendor tables, realtime voice.
        .target(
            name: "Providers",
            dependencies: ["AppCore"],
            exclude: ["Resources/vendors/.gitkeep"],
            resources: [.copy("Resources/vendors")],
            swiftSettings: strict,
            linkerSettings: [
                .linkedFramework("Security"),
                .linkedFramework("Network"),
            ]
        ),

        // MCP server and the hosted Antigravity runner.
        .target(
            name: "AgentHost",
            dependencies: ["AppCore", "Providers"],
            swiftSettings: strict,
            linkerSettings: [
                .linkedFramework("Security"),
                .linkedFramework("Network"),
            ]
        ),

        // Shared helpers for the test targets (controllable clock, fixture paths, fakes).
        .target(
            name: "TestSupport",
            dependencies: ["AppCore"],
            swiftSettings: strict
        ),

        // Calibration, acceptance tasks in FixtureApp and speed for one model
        // (scripts/bench.sh). A developer tool; not part of the app.
        .target(
            name: "Bench",
            dependencies: ["AppCore", "MacBridge", "Providers", "TestSupport"],
            swiftSettings: strict
        ),
        .executableTarget(
            name: "BenchTool",
            dependencies: ["Bench"],
            swiftSettings: strict
        ),

        .testTarget(
            name: "AppCoreTests",
            dependencies: ["AppCore", "TestSupport"],
            resources: [.copy("../fixtures")],
            swiftSettings: strict
        ),
        .testTarget(
            name: "MacBridgeTests",
            // AgentHost: the live safety suite for other AI tools drives
            // FixtureApp through the MCP side's computer bridge.
            dependencies: ["MacBridge", "LegacyCapture", "AppCore", "TestSupport", "AgentHost"],
            resources: [.copy("../fixtures")],
            swiftSettings: strict
        ),
        .testTarget(
            name: "ProvidersTests",
            dependencies: ["Providers", "AppCore", "TestSupport"],
            resources: [.copy("../fixtures")],
            swiftSettings: strict
        ),
        .testTarget(
            name: "AgentHostTests",
            dependencies: ["AgentHost", "Providers", "AppCore", "TestSupport"],
            resources: [.copy("../fixtures")],
            swiftSettings: strict
        ),
        .testTarget(
            name: "BenchTests",
            dependencies: ["Bench", "AppCore", "Providers", "TestSupport"],
            swiftSettings: strict
        ),
    ]
)
