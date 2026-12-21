// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BarDeck",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "BarDeckCore", targets: ["BarDeckCore"]),
        .executable(name: "BarDeck", targets: ["BarDeck"])
    ],
    targets: [
        .target(
            name: "BarDeckCore",
            path: "Sources/BarDeckCore",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "BarDeck",
            dependencies: ["BarDeckCore"],
            path: "Sources/BarDeck",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "BarDeckCoreTests",
            dependencies: ["BarDeckCore"],
            path: "Tests/BarDeckCoreTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
