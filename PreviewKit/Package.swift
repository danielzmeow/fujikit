// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FujiPreviewKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "FujiPreviewKit", targets: ["FujiPreviewKit"]),
        .executable(name: "fuji-preview", targets: ["fuji-preview"]),
    ],
    targets: [
        .target(name: "FujiPreviewKit", resources: [.process("Resources")]),
        .executableTarget(name: "fuji-preview", dependencies: ["FujiPreviewKit"]),
        .testTarget(name: "FujiPreviewKitTests", dependencies: ["FujiPreviewKit"]),
    ]
)
