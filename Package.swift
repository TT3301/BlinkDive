// swift-tools-version: 5.9
import PackageDescription

var targets: [Target] = [
    .target(name: "DiveCore"),
    .executableTarget(name: "DiveReplay", dependencies: ["DiveCore"]),
    .testTarget(name: "DiveCoreTests", dependencies: ["DiveCore"])
]
#if os(macOS)
targets.append(.executableTarget(
    name: "BlinkDive",
    dependencies: ["DiveCore", .product(name: "FluidAudio", package: "FluidAudio")],
    cSettings: [.define("ACCELERATE_NEW_LAPACK")],
    swiftSettings: [.unsafeFlags(["-Xcc", "-DACCELERATE_NEW_LAPACK"])]
))
#endif

let package = Package(
    name: "BlinkDive",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.4")
    ],
    targets: targets
)
