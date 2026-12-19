// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HFSit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "HFSCore", targets: ["HFSCore"]),
        .executable(name: "hfsit", targets: ["hfsit"]),
    ],
    targets: [
        .target(name: "HFSCore"),
        .executableTarget(name: "hfsit", dependencies: ["HFSCore"]),
        .testTarget(name: "HFSCoreTests", dependencies: ["HFSCore"], resources: [.copy("Fixtures")]),
    ]
)
