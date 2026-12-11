// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "modelcraft-cli",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "modelcraft", targets: ["ModelCraftCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/zhang-hongshen/ModelCraftKit.git", from: "0.2.1"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", from: "3.32.3"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        .executableTarget(
            name: "ModelCraftCLI",
            dependencies: [
                .product(name: "ModelCraftKit", package: "ModelCraftKit"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            linkerSettings: [
                // Keep macOS 15 launch compatibility when built with newer SDKs.
                .unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"]),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
