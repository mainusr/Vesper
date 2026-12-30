// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "UsenetEngine", platforms: [.iOS("27.0"), .macOS(.v26)],
    products: [
        .library(name: "UsenetEngine", targets: ["UsenetEngine"]),
        .library(name: "UsenetWire", targets: ["UsenetWire"]),
    ],
    targets: [
        .target(
            name: "CUsenetCrypto",
            linkerSettings: [.linkedLibrary(":libcrypto.so.3", .when(platforms: [.linux]))]),
        // NNTP framing, yEnc and CRC-32, which DownloadEngine uses too.
        .target(name: "UsenetWire", dependencies: ["CUsenetCrypto"]),
        .target(name: "UsenetEngine", dependencies: ["CUsenetCrypto", "UsenetWire"]),
    ])
