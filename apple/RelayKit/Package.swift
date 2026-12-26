// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RelayKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "RelayCore", targets: ["RelayCore"]),
        .library(name: "RelayUI", targets: ["RelayUI"]),
        .library(name: "RelayHost", targets: ["RelayHost"]),
    ],
    targets: [
        // Models, model servers, the OpenCode client, the engine contract and the phone link.
        .target(name: "RelayCore"),
        // The Relay design language: theme, markdown, conversation rows, approval cards.
        .target(name: "RelayUI", dependencies: ["RelayCore"]),
        // Mac only: runs the engine, stores conversations, serves the phone.
        .target(name: "RelayHost", dependencies: ["RelayCore"]),
        .testTarget(name: "RelayCoreTests", dependencies: ["RelayCore"]),
        .testTarget(name: "RelayHostTests", dependencies: ["RelayHost"]),
    ],
    swiftLanguageModes: [.v5]
)
