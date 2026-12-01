// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Lander",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "lander", targets: ["lander"]),
        .library(name: "LanderCore", targets: ["LanderCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
    ],
    targets: [
        .systemLibrary(
            name: "CSQLite",
            path: "Sources/CSQLite",
            providers: [.apt(["libsqlite3-dev"])]
        ),
        .target(
            name: "LanderCore",
            dependencies: ["CSQLite"]
        ),
        .executableTarget(
            name: "lander",
            dependencies: [
                "LanderCore",
                .product(name: "Hummingbird", package: "hummingbird"),
            ]
        ),
        .testTarget(
            name: "LanderCoreTests",
            dependencies: ["LanderCore"]
        ),
    ]
)
