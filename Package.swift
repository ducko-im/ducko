// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Ducko",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "DuckoApp", targets: ["DuckoApp"]),
        .executable(name: "DuckoCLI", targets: ["DuckoCLI"]),
        .library(name: "DuckoCore", targets: ["DuckoCore"]),
        .library(name: "DuckoData", targets: ["DuckoData"]),
        .library(name: "DuckoXMPP", targets: ["DuckoXMPP"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-log", from: "1.11.0"),
        // 2.105.2 through 2.106.0 enable early EOF on macOS 27, which NIOTransport doesn't handle during connect setup yet.
        .package(url: "https://github.com/apple/swift-nio", from: "2.106.1"),
        .package(url: "https://github.com/apple/swift-nio-ssl", from: "2.37.6")
    ],
    targets: [
        .systemLibrary(name: "CLibxml2", path: "Sources/CLibxml2", pkgConfig: "libxml-2.0"),
        .systemLibrary(name: "CDnssd", path: "Sources/CDnssd"),
        .systemLibrary(name: "CWebRTCAudio", path: "Sources/CWebRTCAudio"),
        .binaryTarget(
            name: "WebRTC",
            url: "https://github.com/ducko-im/webrtc-build/releases/download/159.0.0/WebRTC.xcframework.zip",
            checksum: "4776a8b0ad42c8d5a41d7d2c484d06dd639d2a421c9e62664e08a62a7b2a6b98"
        ),

        .target(name: "DuckoXMPP", dependencies: [
            "CLibxml2",
            "CDnssd",
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOTLS", package: "swift-nio"),
            .product(name: "NIOSSL", package: "swift-nio-ssl"),
            .product(name: "Logging", package: "swift-log")
        ]),
        .testTarget(name: "DuckoXMPPTests", dependencies: ["DuckoXMPP", "DuckoTestSupport"], resources: [.copy("Fixtures")]),

        .target(name: "DuckoCore", dependencies: [
            "DuckoXMPP",
            .product(name: "Logging", package: "swift-log")
        ]),
        .target(name: "DuckoTestSupport", dependencies: ["DuckoCore", "DuckoXMPP"], path: "Sources/DuckoTestSupport"),
        .testTarget(name: "DuckoCoreTests", dependencies: ["DuckoCore", "DuckoTestSupport"]),

        .target(name: "DuckoData", dependencies: ["DuckoCore", "DuckoXMPP"]),
        .testTarget(name: "DuckoDataTests", dependencies: ["DuckoData", "DuckoTestSupport"]),

        .target(name: "DuckoUI", dependencies: [
            "DuckoCore",
            .product(name: "Logging", package: "swift-log")
        ]),
        .testTarget(name: "DuckoUITests", dependencies: ["DuckoUI", "DuckoTestSupport"]),

        .target(name: "DuckoMedia", dependencies: [
            "DuckoCore", "CWebRTCAudio", "WebRTC",
            .product(name: "Logging", package: "swift-log")
        ]),
        .testTarget(name: "DuckoMediaTests", dependencies: ["DuckoMedia", "DuckoTestSupport"]),

        .executableTarget(
            name: "DuckoApp",
            dependencies: [
                "DuckoCore",
                "DuckoData",
                "DuckoMedia",
                "DuckoUI",
                "DuckoXMPP",
                "Sparkle",
                .product(name: "Logging", package: "swift-log")
            ]
        ),
        .testTarget(name: "DuckoAppTests", dependencies: ["DuckoApp", "DuckoTestSupport"]),

        .executableTarget(name: "DuckoStatusIconHelper"),

        .executableTarget(
            name: "DuckoCLI",
            dependencies: [
                "DuckoCore",
                "DuckoData",
                "DuckoXMPP",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Logging", package: "swift-log")
            ]
        ),
        .testTarget(name: "DuckoCLITests", dependencies: ["DuckoCLI", "DuckoTestSupport"]),

        .testTarget(name: "DuckoScriptTests")
    ]
)

// System library and binary targets reject swiftSettings.
for target in package.targets where target.type != .system && target.type != .binary {
    target.swiftSettings = (target.swiftSettings ?? []) + [.treatAllWarnings(as: .error)]
}
