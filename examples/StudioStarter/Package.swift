// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StudioStarter",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(name: "FujiKit", path: "../.."),
        .package(name: "FujiPreviewKit", path: "../../PreviewKit"),
    ],
    targets: [
        .executableTarget(name: "StudioStarter", dependencies: [
            .product(name: "FujiKit", package: "FujiKit"),
            .product(name: "FujiPreviewKit", package: "FujiPreviewKit"),
        ]),
        .testTarget(name: "StudioStarterTests", dependencies: [
            "StudioStarter",
            .product(name: "FujiKit", package: "FujiKit"),
            .product(name: "FujiPreviewKit", package: "FujiPreviewKit"),
        ]),
    ]
)
