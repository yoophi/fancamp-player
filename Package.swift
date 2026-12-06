// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AutoFanCam",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "FanCamCore", targets: ["FanCamCore"]),
        .library(name: "FanCamMedia", targets: ["FanCamMedia"]),
        .executable(name: "fancam", targets: ["fancam"]),
        .executable(name: "FanCamApp", targets: ["FanCamApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        // 순수 Swift. Foundation 외의 Apple 프레임워크를 import하지 않는다.
        .target(name: "FanCamCore"),
        // 포트의 구현. AVFoundation, Vision, Core Image를 쓴다.
        .target(name: "FanCamMedia", dependencies: ["FanCamCore"]),
        .executableTarget(
            name: "fancam",
            dependencies: [
                "FanCamCore", "FanCamMedia",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        // SwiftUI 앱. `swift run FanCamApp`으로 실행한다.
        .executableTarget(name: "FanCamApp", dependencies: ["FanCamCore", "FanCamMedia"]),
        .testTarget(name: "FanCamCoreTests", dependencies: ["FanCamCore"]),
        .testTarget(name: "FanCamMediaTests", dependencies: ["FanCamMedia", "FanCamCore"]),
    ],
    swiftLanguageModes: [.v6]
)
