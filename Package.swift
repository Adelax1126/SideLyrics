// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SideLyrics",
    platforms: [.macOS(.v12)],
    targets: [
        .executableTarget(name: "SideLyrics", path: "Sources/SideLyrics")
    ]
)
