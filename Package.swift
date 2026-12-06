// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WhisperStudio",
    platforms: [.macOS(.v14)],
    targets: [
        // Prebuilt whisper.cpp (github.com/ggml-org/whisper.cpp); build_app.sh downloads it.
        .binaryTarget(name: "whisper", path: "Vendor/whisper.xcframework"),
        .executableTarget(
            name: "WhisperStudio",
            dependencies: ["whisper"],
            path: "Sources/WhisperStudio",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
    ]
)
