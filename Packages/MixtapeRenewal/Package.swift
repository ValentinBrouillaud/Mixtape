// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MixtapeRenewal",
    platforms: [.iOS(.v26)],
    products: [
        .library(name: "RenewalApple", targets: ["RenewalApple"]),
        .library(name: "RenewalDevice", targets: ["RenewalDevice"]),
    ],
    dependencies: [
        .package(path: "../RenewalCore"),
        .package(path: "Vendor/SideSign"),
        .package(path: "Vendor/Minimuxer"),
        .package(path: "Vendor/Minimuxer/Common"),
    ],
    targets: [
        .target(name: "RenewalApple", dependencies: [
            .product(name: "RenewalCore", package: "RenewalCore"),
            .product(name: "SideSign", package: "SideSign"),
        ]),
        .target(name: "RenewalDevice", dependencies: [
            .product(name: "RenewalCore", package: "RenewalCore"),
            .product(name: "Minimuxer", package: "Minimuxer"),
            .product(name: "MinimuxerCommon", package: "Common"),
        ]),
    ]
)
