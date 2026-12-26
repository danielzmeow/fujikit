// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FujiTetherStarter",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "FujiKit", path: "../..")],
    targets: [
        .executableTarget(
            name: "FujiTetherStarter",
            dependencies: [.product(name: "FujiKit", package: "FujiKit")]
        ),
        .testTarget(
            name: "FujiTetherStarterTests",
            dependencies: ["FujiTetherStarter", .product(name: "FujiKit", package: "FujiKit")]
        ),
    ]
)
