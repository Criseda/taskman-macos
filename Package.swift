// swift-tools-version: 6.2
// SPDX-License-Identifier: GPL-3.0-only
import PackageDescription

let package = Package(
    name: "TaskMan",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "TaskManKit", targets: ["TaskManKit"]),
        .executable(name: "taskman-bench", targets: ["taskman-bench"]),
    ],
    targets: [
        .target(name: "TaskManKit"),
        .executableTarget(name: "taskman-bench", dependencies: ["TaskManKit"]),
        .testTarget(name: "TaskManKitTests", dependencies: ["TaskManKit"], resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v6]
)
