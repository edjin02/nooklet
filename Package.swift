// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Nooklet",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "Nooklet", exclude: ["UsageView.swift"]),
        .testTarget(name: "NookletTests", dependencies: ["Nooklet"])
    ],
    swiftLanguageModes: [.v5]
)
