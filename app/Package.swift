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
            path: "Sources/RekordCore"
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
                .linkedFramework("Carbon"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .executableTarget(
            name: "RekordTests",
            dependencies: ["RekordCore"],
            path: "Tests/RekordTests"
        )
    ]
)
