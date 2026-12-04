// swift-tools-version:5.9
//
// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import PackageDescription

let package = Package(
    name: "value-swift",
    platforms: [
        .macOS(.v10_15),
        .iOS(.v13),
        .tvOS(.v13),
        .watchOS(.v6),
    ],
    products: [
        .library(name: "ArpabetValue", targets: ["ArpabetValue"]),
    ],
    targets: [
        .target(
            name: "ArpabetValue",
            path: "Sources/ArpabetValue"
        ),
        .testTarget(
            name: "ArpabetValueTests",
            dependencies: ["ArpabetValue"],
            path: "Tests/ArpabetValueTests",
            resources: [.copy("Resources")]
        ),
    ]
)
