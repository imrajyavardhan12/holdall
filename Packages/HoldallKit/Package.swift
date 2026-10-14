// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HoldallKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ShakeDetection", targets: ["ShakeDetection"]),
        .library(name: "ShelfCore", targets: ["ShelfCore"]),
        .library(name: "Activation", targets: ["Activation"]),
    ],
    targets: [
        // Pure gesture recognition. No AppKit, fully deterministic.
        .target(name: "ShakeDetection"),
        // Shelf item model, pasteboard decoding, on-disk item storage, recent-shelf archive.
        .target(name: "ShelfCore"),
        // Global drag observation that turns pointer movement into shelf triggers.
        .target(name: "Activation", dependencies: ["ShakeDetection"]),

        .testTarget(name: "ShakeDetectionTests", dependencies: ["ShakeDetection"]),
        .testTarget(name: "ShelfCoreTests", dependencies: ["ShelfCore"]),
        .testTarget(name: "ActivationTests", dependencies: ["Activation"]),
    ]
)
