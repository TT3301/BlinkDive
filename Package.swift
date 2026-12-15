// swift-tools-version: 5.9
import PackageDescription

var targets: [Target] = [
    .target(name: "DiveCore"),
    .executableTarget(name: "DiveReplay", dependencies: ["DiveCore"]),
    .testTarget(name: "DiveCoreTests", dependencies: ["DiveCore"])
]
#if os(macOS)
targets.append(.executableTarget(name: "BlinkDive", dependencies: ["DiveCore"]))
#endif

let package = Package(name: "BlinkDive", platforms: [.macOS(.v14)], targets: targets)
