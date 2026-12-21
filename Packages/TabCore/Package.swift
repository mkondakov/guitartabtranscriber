// swift-tools-version: 6.2
import PackageDescription

// TabCore: everything except the UI.
//
// Dependency graph (arrows = "depends on"):
//
//   Pipeline ─┬─> AudioInput ──────> TabCore
//             ├─> YouTubeSource ───> AudioInput, YouTubeKit
//             ├─> Separation ──────> DemucsMLX (vendored) ──> mlx-swift
//             ├─> Transcription ───> TabCore (+ Core ML)
//             ├─> Fingering ───────> Chords ──> TabCore
//             └─> TabExport ───────> TabCore
//   Playback ──> TabCore (+ AVFoundation)   used by the app for synced playback
//
// TabCore, Fingering, TabExport and the Basic Pitch post-processing are pure Swift
// and carry the bulk of the unit tests.
let package = Package(
    name: "TabCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TabCore", targets: ["TabCore"]),
        .library(name: "AudioInput", targets: ["AudioInput"]),
        .library(name: "YouTubeSource", targets: ["YouTubeSource"]),
        .library(name: "Transcription", targets: ["Transcription"]),
        .library(name: "Separation", targets: ["Separation"]),
        .library(name: "Chords", targets: ["Chords"]),
        .library(name: "Fingering", targets: ["Fingering"]),
        .library(name: "TabExport", targets: ["TabExport"]),
        .library(name: "Pipeline", targets: ["Pipeline"]),
        .library(name: "Playback", targets: ["Playback"]),
        .executable(name: "tab-cli", targets: ["tab-cli"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift.git", exact: "0.30.6"),
        // Pinned to a main-branch revision: YouTube changes often and fixes land there before tags.
        .package(url: "https://github.com/alexeichhorn/YouTubeKit.git", revision: "7618e15c0fe10c8b0aff86b7241cd90cbe447f35"),
    ],
    targets: [
        .target(name: "TabCore"),
        .target(name: "AudioInput", dependencies: ["TabCore"]),
        .target(
            name: "YouTubeSource",
            dependencies: ["TabCore", "AudioInput", .product(name: "YouTubeKit", package: "YouTubeKit")]
        ),
        .target(name: "Transcription", dependencies: ["TabCore"]),
        .target(
            name: "DemucsMLX",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
            ],
            exclude: ["LICENSE", "VENDORED.md"]
        ),
        .target(name: "Separation", dependencies: ["TabCore", "DemucsMLX"]),
        .target(name: "Chords", dependencies: ["TabCore"]),
        .target(name: "Fingering", dependencies: ["TabCore", "Chords"]),
        .target(name: "TabExport", dependencies: ["TabCore"]),
        .target(
            name: "Pipeline",
            dependencies: ["TabCore", "AudioInput", "YouTubeSource", "Transcription", "Separation", "Fingering", "TabExport"]
        ),
        .target(name: "Playback", dependencies: ["TabCore"]),
        .executableTarget(name: "tab-cli", dependencies: ["Pipeline", "Playback", "AudioInput", "Chords"]),

        .testTarget(name: "TabCoreTests", dependencies: ["TabCore"]),
        .testTarget(name: "AudioInputTests", dependencies: ["AudioInput"]),
        .testTarget(name: "TranscriptionTests", dependencies: ["Transcription", "AudioInput"]),
        .testTarget(name: "FingeringTests", dependencies: ["Fingering"]),
        .testTarget(name: "ChordsTests", dependencies: ["Chords", "Fingering"]),
        .testTarget(name: "TabExportTests", dependencies: ["TabExport"]),
        .testTarget(name: "PipelineTests", dependencies: ["Pipeline", "YouTubeSource"]),
        .testTarget(name: "YouTubeSourceTests", dependencies: ["YouTubeSource"]),
        .testTarget(name: "DemucsMLXTests", dependencies: ["DemucsMLX"]),
        .testTarget(name: "PlaybackTests", dependencies: ["Playback", "Fingering"]),
    ]
)
