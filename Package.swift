// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NoteWall",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")],
    targets: [
        .executableTarget(
            name: "NoteWall",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/NoteWall"
        )
    ]
)
