// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PocketLog",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "PocketLogCore", targets: ["PocketLogCore"]),
        .executable(name: "PocketLog", targets: ["PocketLogApp"])
    ],
    targets: [
        .target(
            name: "PocketLogCore",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "PocketLogApp",
            dependencies: ["PocketLogCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "PocketLogCoreTests",
            dependencies: ["PocketLogCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
