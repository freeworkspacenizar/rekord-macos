// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Rekord",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "RekordCore", targets: ["RekordCore"]),
        .executable(name: "Rekord", targets: ["Rekord"])
    ],
    targets: [
        .target(
            name: "RekordCore",
            path: "Sources/RekordCore",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreText"),
                .linkedFramework("ImageIO")
            ]
        ),
        .executableTarget(
            name: "Rekord",
            dependencies: ["RekordCore"],
            path: "Sources/Rekord",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreText"),
                .linkedFramework("Carbon"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("ImageIO"),
                .linkedFramework("AudioToolbox")
            ]
        ),
        .executableTarget(
            name: "RekordTests",
            dependencies: ["RekordCore"],
            path: "Tests/RekordTests"
        )
    ]
)
