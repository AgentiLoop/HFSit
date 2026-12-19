// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HFSme",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "HFSCore", targets: ["HFSCore"]),
        .executable(name: "hfsme", targets: ["hfsme"]),
    ],
    targets: [
        .target(name: "HFSCore"),
        .executableTarget(name: "hfsme", dependencies: ["HFSCore"]),
        .testTarget(name: "HFSCoreTests", dependencies: ["HFSCore"], resources: [.copy("Fixtures")]),
    ]
)
