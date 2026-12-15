// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DHCPTool",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "DHCPToolShared", targets: ["DHCPToolShared"]),
        .library(name: "DHCPServerCore", targets: ["DHCPServerCore"]),
        .library(name: "BMCDiscoveryCore", targets: ["BMCDiscoveryCore"]),
        .library(name: "DHCPToolAppCore", targets: ["DHCPToolAppCore"]),
        .executable(name: "DHCPToolApp", targets: ["DHCPToolApp"]),
        .executable(name: "DHCPHelper", targets: ["DHCPHelper"]),
        .executable(name: "DHCPToolTests", targets: ["DHCPToolTests"])
    ],
    targets: [
        .target(name: "DHCPToolShared"),
        .target(name: "DHCPServerCore", dependencies: ["DHCPToolShared"]),
        .target(name: "BMCDiscoveryCore", dependencies: ["DHCPToolShared", "DHCPServerCore"]),
        .target(name: "DHCPToolAppCore", dependencies: ["DHCPToolShared", "DHCPServerCore", "BMCDiscoveryCore"]),
        .executableTarget(
            name: "DHCPToolApp",
            dependencies: ["DHCPToolShared", "DHCPToolAppCore", "BMCDiscoveryCore"]
        ),
        .executableTarget(
            name: "DHCPHelper",
            dependencies: ["DHCPToolShared", "DHCPServerCore"]
        ),
        .executableTarget(
            name: "DHCPToolTests",
            dependencies: ["DHCPToolShared", "DHCPServerCore", "BMCDiscoveryCore", "DHCPToolAppCore"]
        )
    ]
)
