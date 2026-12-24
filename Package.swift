// swift-tools-version: 5.10
import PackageDescription

let speex = Target.Dependency.product(name: "speex", package: "CSpeex")

let package = Package(
    name: "Glide",
    platforms: [.macOS(.v14)],
    dependencies: [
        // CSpeex 1.2.1, pinned for repeatable builds.
        .package(url: "https://github.com/sbooth/CSpeex.git", revision: "ba33fd93d54d8e7fc93b8a1d27991e756bac7345")
    ],
    targets: [
        .target(name: "GlideCore"),
        .target(name: "GlideMicIPC"),
        .target(name: "MicBuffer"),
        .target(name: "TouchBridge", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(name: "GlideMicHelper", dependencies: ["GlideMicIPC"]),
        .executableTarget(name: "Glide", dependencies: [
            "GlideCore", "TouchBridge", "MicBuffer", speex, "GlideMicIPC"
        ]),
        .testTarget(name: "GlideCoreTests", dependencies: ["GlideCore"]),
        .testTarget(name: "GlideMicHelperTests", dependencies: ["GlideMicHelper", "GlideMicIPC"]),
        .testTarget(name: "GlideTests", dependencies: [
            "Glide", "GlideCore", "GlideMicIPC", "GlideMicHelper", "MicBuffer", speex
        ])
    ]
)
