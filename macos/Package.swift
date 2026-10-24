// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "ScreenSage",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ScreenSage", targets: ["ScreenSage"]),
    ],
    targets: [
        .executableTarget(name: "ScreenSage"),
        .testTarget(name: "ScreenSageTests", dependencies: ["ScreenSage"]),
    ]
)
