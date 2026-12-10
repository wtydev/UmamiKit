// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UmamiKit",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
        .tvOS(.v16),
        .watchOS(.v9),
        .visionOS(.v1),
    ],
    products: [
        .library(name: "UmamiKit", targets: ["UmamiKit"]),
    ],
    targets: [
        .target(
            name: "UmamiKit",
            resources: [
                // Copied to the bundle root so Xcode merges it into the app's
                // privacy report instead of nesting it under a folder.
                .copy("PrivacyInfo.xcprivacy"),
            ]
        ),
        .testTarget(
            name: "UmamiKitTests",
            dependencies: ["UmamiKit"]
        ),
    ]
)
