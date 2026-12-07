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
    dependencies: [
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.21.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "4.5.2"),
        .package(url: "https://github.com/apple/swift-asn1.git", from: "1.1.0")
    ],
    targets: [
        .target(
            name: "MacroDeckCore",
            dependencies: [
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SwiftASN1", package: "swift-asn1")
            ],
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
            dependencies: [
                "MacroDeckCore",
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SwiftASN1", package: "swift-asn1")
            ],
            path: "Tests/MacroDeckCoreTests"
        )
    ]
)
