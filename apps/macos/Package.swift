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
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.2.0"),
        .package(url: "https://github.com/apple/swift-asn1.git", from: "1.1.0"),
        .package(url: "https://github.com/pointfreeco/swift-issue-reporting.git", from: "2.1.2"),
        .package(url: "https://github.com/Clipy/Sauce.git", from: "2.5.2")
    ],
    targets: [
        .target(
            name: "MacroDeckCore",
            dependencies: [
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "IssueReporting", package: "swift-issue-reporting"),
                .product(name: "Sauce", package: "Sauce")
            ],
            path: "Sources/MacroDeckCore",
            linkerSettings: [
                .linkedFramework("Network"),
                .linkedFramework("Security"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("Vision"),
                .linkedFramework("ScreenCaptureKit")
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
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "IssueReportingTestSupport", package: "swift-issue-reporting")
            ],
            path: "Tests/MacroDeckCoreTests",
            linkerSettings: [
                .linkedFramework("WebKit")
            ]
        )
    ]
)
