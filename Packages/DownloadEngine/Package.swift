// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "DownloadEngine",
    platforms: [.iOS("27.0"), .macOS(.v26)],
    products: [
        .library(name: "DownloadEngine", targets: ["DownloadEngine"]),
    ],
    dependencies: [.package(path: "../UsenetEngine")],
    targets: [
        .target(
            name: "DownloadEngine",
            dependencies: [.product(name: "UsenetWire", package: "UsenetEngine")]),
    ]
)
