// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SelfUpdate",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SelfUpdate", targets: ["SelfUpdate"]),
    ],
    targets: [
        .target(name: "SelfUpdate"),
        .testTarget(name: "SelfUpdateTests", dependencies: ["SelfUpdate"]),
    ]
)
