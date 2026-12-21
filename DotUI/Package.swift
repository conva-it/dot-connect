// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DotUI",
    platforms: [.macOS(.v14)],
    products: [.library(name: "DotUI", type: .static, targets: ["DotUI"])],
    targets: [.target(name: "DotUI"), .testTarget(name: "DotUITests", dependencies: ["DotUI"])]
)
