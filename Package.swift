// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VoxSRT",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "VoxSRT",
            path: "Sources/VoxSRT"
        )
    ]
)
