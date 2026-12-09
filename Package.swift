// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Pitstop",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Pitstop",
            path: "Sources/Pitstop"
        )
    ]
)
