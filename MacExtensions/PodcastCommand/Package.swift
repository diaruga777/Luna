// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PodcastCommand",
    platforms: [.macOS(.v15)],
    products: [.library(name: "PodcastCommand", targets: ["PodcastCommand"])],
    dependencies: [.package(path: "../../LunaLibraries"), .package(path: "../MediaTools")],
    targets: [
        .target(name: "PodcastCommand", dependencies: [
            "MediaTools",
            .product(name: "LunaVaultBEP", package: "LunaLibraries"),
            .product(name: "LunaMusicFiles", package: "LunaLibraries"),
            .product(name: "LunaVaultMacPeer", package: "LunaLibraries"),
        ], path: "Sources"),
        .testTarget(name: "PodcastCommandTests", dependencies: ["PodcastCommand"]),
    ],
    swiftLanguageModes: [.v5]
)
