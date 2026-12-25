// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FitnessPlaylistApp",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FitnessPlaylistApp", targets: ["FitnessPlaylistApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(
            url: "https://github.com/w20labs/onnxruntime-swift-package-manager.git",
            exact: "1.24.2"
        )
    ],
    targets: [
        .executableTarget(
            name: "FitnessPlaylistApp",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "onnxruntime", package: "onnxruntime-swift-package-manager")
            ],
            path: "FitnessPlaylistApp",
            resources: [
                .copy("Resources/Models/beat_this_small0.onnx"),
                .copy("Resources/Models/beat_this_final0.onnx"),
                .copy("Resources/Models/logmel.onnx"),
                .copy("Resources/Models/LICENSE-beat-this.txt")
            ]
        ),
        .testTarget(
            name: "FitnessPlaylistAppTests",
            dependencies: ["FitnessPlaylistApp"],
            path: "FitnessPlaylistAppTests",
            exclude: ["Fixtures"]
        )
    ]
)
