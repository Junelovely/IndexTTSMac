// swift-tools-version: 5.10
import PackageDescription

// The build script stages this manifest alongside pinned local dependencies.
let package = Package(name: "IndexTTSMac", platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../mlx-swift")],
    targets: [
        .target(name: "IndexTTS2Kit", dependencies:
            ["MLX", "MLXNN", "MLXFFT", "MLXFast", "MLXRandom", "MLXLinalg"].map {
                .product(name: $0, package: "mlx-swift")
            }),
        .executableTarget(name: "IndexTTSMac", dependencies: [
            "IndexTTS2Kit", .product(name: "MLX", package: "mlx-swift")
        ])
    ])
