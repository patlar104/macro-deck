// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacroDeckMacOS",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "MacroDeckCore", targets: ["MacroDeckCore"]),
        .executable(name: "MacroDeckApp", targets: ["MacroDeckApp"])
    ],
    targets: [
        .target(
            name: "MacroDeckCore",
            path: "Sources/MacroDeckCore",
            linkerSettings: [
                .linkedFramework("Network"),
                .linkedFramework("Security"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices")
            ]
        ),
        .executableTarget(
            name: "MacroDeckApp",
            dependencies: ["MacroDeckCore"],
            path: "Sources/MacroDeckApp",
            linkerSettings: [
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "MacroDeckCoreTests",
            dependencies: ["MacroDeckCore"],
            path: "Tests/MacroDeckCoreTests"
        )
    ]
)
