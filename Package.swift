// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Tappy",
    platforms: [.macOS(.v26)],
    dependencies: [
        // Runs Parakeet. Only its speech recognition is wanted, so its other parts stay out.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: []),
    ],
    targets: [
        .executableTarget(
            name: "Tappy",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/Tappy",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
