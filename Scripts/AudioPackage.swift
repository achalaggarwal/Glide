// swift-tools-version: 5.10
import PackageDescription

let audio: [SwiftSetting] = [.define("GLIDE_MICROPHONE")]
let speex = Target.Dependency.product(name: "speex", package: "CSpeex")

let package = Package(
    name: "Glide",
    platforms: [.macOS(.v14)],
    dependencies: [
        // CSpeex 1.2.1, pinned to the microphone build.
        .package(url: "https://github.com/sbooth/CSpeex.git", revision: "ba33fd93d54d8e7fc93b8a1d27991e756bac7345")
    ],
    targets: [
        .target(name: "GlideCore", swiftSettings: audio),
        .target(name: "GlideMicIPC", swiftSettings: audio),
        .target(name: "MicBuffer"),
        .target(name: "TouchBridge", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(name: "GlideMicHelper", dependencies: ["GlideMicIPC"], swiftSettings: audio),
        .executableTarget(name: "Glide", dependencies: [
            "GlideCore", "TouchBridge", "MicBuffer", speex, "GlideMicIPC"
        ], swiftSettings: audio),
        .testTarget(name: "GlideCoreTests", dependencies: ["GlideCore"], swiftSettings: audio),
        .testTarget(name: "GlideMicHelperTests", dependencies: ["GlideMicHelper"], swiftSettings: audio),
        .testTarget(name: "GlideTests", dependencies: [
            "Glide", "GlideCore", "GlideMicIPC", "GlideMicHelper", "MicBuffer", speex
        ], swiftSettings: audio)
    ]
)
