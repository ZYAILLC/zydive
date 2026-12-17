// swift-tools-version: 6.0
// Island spike: the ZyDive floating island on notched and plain displays.
import PackageDescription

let package = Package(
    name: "IslandSpike",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(name: "IslandSpike", path: "Sources/IslandSpike")
    ]
)
