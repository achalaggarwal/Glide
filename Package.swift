// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Glide",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "GlideCore"),
        .target(name: "TouchBridge", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(name: "Glide", dependencies: ["GlideCore", "TouchBridge"]),
        .testTarget(name: "GlideTests", dependencies: ["Glide", "GlideCore"]),
        .testTarget(name: "GlideCoreTests", dependencies: ["GlideCore"])
    ]
)
