// swift-tools-version: 6.0
import PackageDescription

// The macOS app and resources are built by XcodeGen. SwiftPM runs the hostless core suite.
let package = Package(
    name: "Velo",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "VeloAtomics"),
        .target(name: "VeloCore", dependencies: ["VeloAtomics"]),
        .testTarget(name: "VeloCoreTests", dependencies: ["VeloCore"]),
    ]
)
