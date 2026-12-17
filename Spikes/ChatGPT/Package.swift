// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ChatGPTSpike",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "chatgpt-spike", targets: ["chatgpt-spike"]),
    ],
    targets: [
        .target(name: "ChatGPTSpikeCore"),
        .executableTarget(name: "chatgpt-spike", dependencies: ["ChatGPTSpikeCore"]),
        .testTarget(name: "ChatGPTSpikeCoreTests", dependencies: ["ChatGPTSpikeCore"]),
    ]
)
