// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BlinkDiveMobileCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "BlinkDiveMobileCore",
            targets: ["BlinkDiveMobileCore"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.4")
    ],
    targets: [
        .target(
            name: "BlinkDiveMobileCore",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/BlinkDiveMobileCore"
        ),
        .testTarget(
            name: "BlinkDiveMobileCoreTests",
            dependencies: ["BlinkDiveMobileCore"],
            path: "Tests/BlinkDiveMobileCoreTests"
        )
    ]
)
