// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "score-prep",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ScorePrepCore", targets: ["ScorePrepCore"]),
        .library(name: "ScorePrepPlatform", targets: ["ScorePrepPlatform"]),
        .executable(name: "score-prep", targets: ["score-prep"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        // Pure Swift image analysis. No Apple frameworks, so it builds and tests on Linux.
        // Always optimized: the pixel loops are ~30x slower at -Onone, which made Debug builds of
        // the app take ~4 s per page. (Unsafe flags are fine for a root/local package.)
        .target(name: "ScorePrepCore", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // macOS adapters (ImageIO / Core Graphics). Compiles to nothing on other platforms.
        .target(name: "ScorePrepPlatform", dependencies: ["ScorePrepCore"]),
        .executableTarget(
            name: "score-prep",
            dependencies: [
                "ScorePrepCore",
                "ScorePrepPlatform",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "ScorePrepCoreTests", dependencies: ["ScorePrepCore"]),
        // macOS only (PDF in/out); compiles to nothing elsewhere. Not run in CI.
        .testTarget(name: "ScorePrepPlatformTests", dependencies: ["ScorePrepCore", "ScorePrepPlatform"]),
    ]
)
