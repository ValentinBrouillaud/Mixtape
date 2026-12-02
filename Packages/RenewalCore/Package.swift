// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RenewalCore",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [.library(name: "RenewalCore", targets: ["RenewalCore"])],
    targets: [
        .target(name: "RenewalCore"),
        .testTarget(name: "RenewalCoreTests", dependencies: ["RenewalCore"]),
    ]
)
