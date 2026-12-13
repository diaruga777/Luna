// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MediaTools",
    platforms: [.macOS(.v15)],
    products: [.library(name: "MediaTools", targets: ["MediaTools"])],
    dependencies: [.package(path: "../../LunaLibraries")],
    targets: [
        .target(name: "MediaTools", dependencies: [
            .product(name: "LunaVaultBEP", package: "LunaLibraries"),
            .product(name: "LunaMusicFiles", package: "LunaLibraries"),
        ], path: "Sources"),
    ],
    swiftLanguageModes: [.v5]
)
