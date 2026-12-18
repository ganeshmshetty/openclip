// swift-tools-version: 6.0

import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("InternalImportsByDefault")
]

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
        .library(
            name: "OpenSelectionDiagnostics",
            targets: ["OpenSelectionDiagnostics"]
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
            dependencies: [],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "OpenSelection",
            dependencies: ["OpenSelectionCore"],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "OpenSelectionDiagnostics",
            dependencies: ["OpenSelection", "OpenSelectionCore"],
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "openselection-diagnose",
            dependencies: ["OpenSelectionDiagnostics"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OpenSelectionTests",
            dependencies: ["OpenSelection", "OpenSelectionCore", "OpenSelectionDiagnostics"],
            swiftSettings: swiftSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
