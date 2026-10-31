// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GitFuseCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "GitFuseCore", targets: ["GitFuseCore"]),
    ],
    targets: [
        .target(name: "GitFuseCore"),
        .testTarget(name: "GitFuseCoreTests", dependencies: ["GitFuseCore"]),
    ]
)
