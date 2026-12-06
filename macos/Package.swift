// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Lento",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Lento", targets: ["Lento"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1")
    ],
    targets: [
        .target(
            name: "CLentoCore",
            path: "Sources/CLentoCore",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "Lento",
            dependencies: [
                "CLentoCore",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/Lento",
            linkerSettings: [
                .linkedLibrary("lento_core"),
                .linkedLibrary("c++"),
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("Metal"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Foundation"),
                .linkedFramework("ServiceManagement")
            ]
        )
    ]
)
