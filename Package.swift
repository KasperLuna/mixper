// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FitnessPlaylistApp",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FitnessPlaylistApp", targets: ["FitnessPlaylistApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")
    ],
    targets: [
        .executableTarget(
            name: "FitnessPlaylistApp",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "FitnessPlaylistApp"
        ),
        .testTarget(
            name: "FitnessPlaylistAppTests",
            dependencies: ["FitnessPlaylistApp"],
            path: "FitnessPlaylistAppTests",
            resources: [.copy("Fixtures")]
        )
    ]
)
