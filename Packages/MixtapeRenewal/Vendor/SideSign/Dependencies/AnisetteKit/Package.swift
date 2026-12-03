// swift-tools-version: 6.0
//
//  Package.swift
//  AnisetteKit
//
//  Created by Magesh K on 20/07/26.
//  Copyright © 2026 Magesh K. All rights reserved.
//

import PackageDescription

// Mixtape uses only its explicitly supplied HTTPS Anisette provider. Keep the
// Swift protocol/provisioning code without compiling the local ODA emulator.
// The upstream Unicorn device binary requires iOS 26.5 and cannot ship in the
// iOS 18 product. Native sources remain preserved under their original license.

let package = Package(
    name: "AnisetteKit",
    platforms: [
        .iOS(.v15),
        .macOS(.v12)
    ],
    products: [
        .library(
            name: "AnisetteKit",
            targets: ["AnisetteKit"]
        )
    ],
    dependencies: [],
    targets: [
        .target(
            name: "AnisetteKit",
            dependencies: [],
            path: ".",
            exclude: [
                "Package.swift",
                "Native", 
                "Tests",
                "README.md",
                "UPSTREAM.json",
                "LICENSE"
            ],
            sources: ["Sources"]
        )
    ]
)
