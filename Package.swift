// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ArborisAIOS",
    platforms: [
        .iOS(.v18),
        .macOS(.v15)
    ],
    products: [
        .library(name: "GSDXOmni", targets: ["GSDXOmni"]),
        .library(name: "MetalEngine", targets: ["MetalEngine"]),
        .library(name: "SpatialUI", targets: ["SpatialUI"]),
        .library(name: "IntentAndResearch", targets: ["IntentAndResearch"]),
        .library(name: "Monetization", targets: ["Monetization"])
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
        .target(
            name: "MetalEngine",
            dependencies: ["GSDXOmni", "GSDXOmniC"],
            resources: [.copy("Shaders")]
        ),
        .target(
            name: "SpatialUI",
            dependencies: ["GSDXOmni", "MetalEngine"]
        ),
        .target(
            name: "IntentAndResearch",
            dependencies: ["GSDXOmni", "GSDXOmniC", "MetalEngine", "SpatialUI"]
        ),
        .target(
            name: "Monetization",
            dependencies: ["SpatialUI"]
        ),
        .testTarget(
            name: "GSDXOmniTests",
            dependencies: ["GSDXOmni"]
        ),
        .testTarget(
            name: "MetalEngineTests",
            dependencies: ["MetalEngine", "GSDXOmni"]
        ),
        .testTarget(
            name: "SpatialUITests",
            dependencies: ["SpatialUI", "MetalEngine"]
        ),
        .testTarget(
            name: "IntentAndLensTests",
            dependencies: ["IntentAndResearch", "SpatialUI", "MetalEngine", "GSDXOmni"]
        ),
        .testTarget(
            name: "ReleaseIntegrationTests",
            dependencies: ["GSDXOmni", "MetalEngine", "SpatialUI", "IntentAndResearch", "Monetization"]
        )
    ]
)
