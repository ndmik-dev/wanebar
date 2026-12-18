// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WaneBar",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "WaneCore", targets: ["WaneCore"]),
        .executable(name: "wane", targets: ["wane"]),
        .executable(name: "WaneApp", targets: ["WaneApp"]),
    ],
    targets: [
        .target(name: "WaneCore", path: "Sources/WaneCore"),
        .executableTarget(name: "wane", dependencies: ["WaneCore"], path: "Sources/wane"),
        .executableTarget(name: "WaneApp", dependencies: ["WaneCore"], path: "Sources/WaneApp"),
        .testTarget(name: "WaneAppTests", dependencies: ["WaneApp", "WaneCore"]),
        .testTarget(name: "WaneCoreTests", dependencies: ["WaneCore"], path: "Tests/WaneCoreTests",
                    resources: [.copy("Fixtures")]),
    ]
)
