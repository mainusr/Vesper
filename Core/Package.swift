// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "VesperCore", platforms: [.iOS("27.0"), .macOS(.v26)],
    products: [
        .library(name: "VesperCore", targets: ["VesperCore"]),
        .library(name: "VesperWidgetShared", targets: ["VesperWidgetShared"]),
    ],
    targets: [
        .target(name: "VesperCore"),
        .target(name: "VesperWidgetShared"),
    ])
