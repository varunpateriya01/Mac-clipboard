// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ClipShelf",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "ClipShelfCore",
            path: "Sources/ClipShelfCore"
        ),
        .executableTarget(
            name: "ClipShelf",
            dependencies: ["ClipShelfCore"],
            path: "Sources/ClipShelf"
        ),
    ]
)
