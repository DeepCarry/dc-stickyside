// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "StickySide",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")],
    targets: [
        .executableTarget(
            name: "StickySide",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/StickySide"
        )
    ]
)
