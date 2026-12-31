// swift-tools-version: 6.2
import PackageDescription

// LocalCutCore holds the models and algorithms. LocalCutPlatform holds the
// AVFoundation, ScreenCaptureKit, WebRTC and Lottie code that the app reuses.
// README.md states what each may import.
let package = Package(
    name: "LocalCutCore",
    platforms: [
        .macOS("27.0"),
    ],
    products: [
        .library(name: "LocalCutCore", targets: ["LocalCutCore"]),
        .library(name: "LocalCutPlatform", targets: ["LocalCutPlatform"]),
    ],
    dependencies: [
        .package(url: "https://github.com/webrtc-sdk/Specs.git", exact: "125.6422.09"),
        .package(url: "https://github.com/airbnb/lottie-ios.git", exact: "4.6.1"),
    ],
    targets: [
        .target(name: "LocalCutCore", swiftSettings: [.strictMemorySafety()]),
        .testTarget(name: "LocalCutCoreTests", dependencies: ["LocalCutCore"]),
        .target(
            name: "LocalCutPlatform",
            dependencies: [
                "LocalCutCore",
                .product(name: "Lottie", package: "lottie-ios"),
                .product(name: "WebRTC", package: "Specs"),
            ]),
    ])
