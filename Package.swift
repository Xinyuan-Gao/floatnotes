// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FloatNotes",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "FloatNotes",
            path: "Sources/FloatNotes",
            resources: [
                .copy("Resources/EdgeTabPaperGrain.png"),
                .copy("Resources/EdgeTabHills.png"),
                .copy("Resources/EdgeTabBambooStone.png"),
            ]
        )
    ]
)
