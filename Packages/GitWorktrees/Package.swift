// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GitWorktrees",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GitWorktrees", targets: ["GitWorktrees"]),
    ],
    targets: [
        .target(name: "GitWorktrees"),
        .testTarget(name: "GitWorktreesTests", dependencies: ["GitWorktrees"]),
    ]
)
