// swift-tools-version: 6.2
//
//  Package.swift
//  TorrentKit
//
//  A from-scratch, pure-Swift BitTorrent engine. No libtorrent, no boost, no C++.
//  Networking via Network.framework + URLSession, hashing via CryptoKit.
//
//  Module layout under Sources/TorrentKit mirrors the design in DESIGN.md.
//  Slice ordering (A -> B -> C -> D) is documented there; everything compiles
//  as one library target — slices are a *build/test* sequencing, not separate
//  SwiftPM targets, so cross-module Swift `internal` access stays simple.

import PackageDescription

let package = Package(
    name: "TorrentKit",
    platforms: [
        // Deployment target macOS 26+ / iOS 26+. Newest first-party APIs only.
        .macOS(.v26),
        .iOS(.v26)
    ],
    products: [
        .library(
            name: "TorrentKit",
            targets: ["TorrentKit"]
        ),
        .executable(
            name: "torrentkit-cli",
            targets: ["torrentkit-cli"]
        )
    ],
    targets: [
        .target(
            name: "TorrentKit",
            dependencies: [],
            swiftSettings: [
                // Swift 6 language mode: full data-race safety.
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "torrentkit-cli",
            dependencies: ["TorrentKit"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "TorrentKitTests",
            dependencies: ["TorrentKit"],
            resources: [
                .copy("Fixtures")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
