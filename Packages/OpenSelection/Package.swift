// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "OpenSelection",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "OpenSelectionCore",
            targets: ["OpenSelectionCore"]
        ),
        .library(
            name: "OpenSelection",
            targets: ["OpenSelection"]
        ),
        .executable(
            name: "openselection-diagnose",
            targets: ["openselection-diagnose"]
        ),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "OpenSelectionCore",
            dependencies: []
        ),
        .target(
            name: "OpenSelection",
            dependencies: ["OpenSelectionCore"]
        ),
        .executableTarget(
            name: "openselection-diagnose",
            dependencies: ["OpenSelection"]
        ),
        .testTarget(
            name: "OpenSelectionTests",
            dependencies: ["OpenSelection", "OpenSelectionCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
