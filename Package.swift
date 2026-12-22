// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MCSource",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "MCSource", targets: ["MCSource"]),
        .executable(name: "mcsource-cli", targets: ["mcsource-cli"]),
    ],
    targets: [
        .target(name: "MCSourceCore"),
        .executableTarget(name: "MCSource", dependencies: ["MCSourceCore"]),
        .executableTarget(name: "mcsource-cli", dependencies: ["MCSourceCore"]),
        .testTarget(name: "MCSourceCoreTests", dependencies: ["MCSourceCore"]),
        .testTarget(name: "MCSourceTests", dependencies: ["MCSource", "MCSourceCore"]),
    ]
)
