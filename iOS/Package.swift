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
    targets: [
        .target(
            name: "BlinkDiveMobileCore",
            path: "Sources/BlinkDiveMobileCore"
        ),
        .testTarget(
            name: "BlinkDiveMobileCoreTests",
            dependencies: ["BlinkDiveMobileCore"],
            path: "Tests/BlinkDiveMobileCoreTests"
        )
    ]
)
