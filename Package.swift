// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ArborisAIOS",
    platforms: [
        .iOS(.v18),
        .macOS(.v15)
    ],
    products: [
        .library(name: "GSDXOmni", targets: ["GSDXOmni"])
    ],
    targets: [
        .target(
            name: "GSDXOmniC",
            publicHeadersPath: "include"
        ),
        .target(
            name: "GSDXOmni",
            dependencies: ["GSDXOmniC"]
        ),
        .testTarget(
            name: "GSDXOmniTests",
            dependencies: ["GSDXOmni"]
        )
    ]
)
