// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SoundEqualizer",
    platforms: [
        // Core Audio Process Taps (CATapDescription) require macOS 14.2.
        .macOS("14.2"),
    ],
    targets: [
        // Realtime DSP + Core Audio IOProc, written in C (no allocations/locks on the audio thread).
        .target(
            name: "EQDSP",
            path: "Sources/EQDSP",
            linkerSettings: [.linkedFramework("CoreAudio")]
        ),
        // SwiftUI menu-bar app.
        .executableTarget(
            name: "SoundEqualizer",
            dependencies: ["EQDSP"],
            path: "Sources/SoundEqualizer",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "EQDSPTests",
            dependencies: ["EQDSP"],
            path: "Tests/EQDSPTests"
        ),
    ]
)
