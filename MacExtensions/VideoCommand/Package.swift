// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VideoCommand",
    platforms: [.macOS(.v15)],
    products: [.library(name: "VideoCommand", targets: ["VideoCommand"])],
    dependencies: [.package(path: "../../LunaLibraries"), .package(path: "../MediaTools")],
    targets: [
        .target(name: "VideoCommand", dependencies: [
            "MediaTools",
            .product(name: "LunaVaultBEP", package: "LunaLibraries"),
            .product(name: "LunaMusicFiles", package: "LunaLibraries"),
            .product(name: "LunaVaultMacPeer", package: "LunaLibraries"),
        ], path: "Sources"),
        .testTarget(name: "VideoCommandTests", dependencies: ["VideoCommand"]),
    ],
    swiftLanguageModes: [.v5]
)
