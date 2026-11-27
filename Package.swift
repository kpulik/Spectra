// swift-tools-version:6.0
import PackageDescription

// Spectra is built with SwiftPM rather than an .xcodeproj because this machine has no
// Xcode at `xcode-select` (Command Line Tools only). `swift build` / `swift test` work
// from the CLT toolchain; Scripts/build-app.sh assembles the signed-less .app bundle.
// Xcode can still open Package.swift directly.
//
// Swift 5 language mode is deliberate: the concurrency design here is actor-isolated by
// construction (collectors live inside MetricsSampler, snapshots are Sendable value
// types), and v5 mode keeps the build free of churn from strict-concurrency diagnostics
// that would not change the runtime behaviour. See CLAUDE.md for the migration path.
let swiftSettings: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Spectra",
    platforms: [.macOS("14.0")],
    products: [
        .library(name: "SpectraCore", targets: ["SpectraCore"]),
        .executable(name: "Spectra", targets: ["SpectraApp"]),
    ],
    targets: [
        .target(
            name: "SpectraCore",
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "SpectraApp",
            dependencies: ["SpectraCore"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "SpectraCoreTests",
            dependencies: ["SpectraCore"],
            swiftSettings: swiftSettings
        ),
        // Covers the presentation layer: menu bar rendering and metric resolution, where
        // "the window is sized correctly" is a property worth asserting rather than eyeballing.
        .testTarget(
            name: "SpectraAppTests",
            dependencies: ["SpectraApp", "SpectraCore"],
            swiftSettings: swiftSettings
        ),
    ]
)
