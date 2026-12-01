// swift-tools-version: 6.0
import PackageDescription

#if os(Windows)
let package = Package(
    name: "VibeToken",
    products: [.library(name: "CloudQuotaKit", targets: ["CloudQuotaKit"])],
    targets: [.target(name: "CloudQuotaKit"), .testTarget(name: "CloudQuotaKitTests", dependencies: ["CloudQuotaKit"])]
)
#else
let package = Package(
    name: "VibeToken",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "CloudQuotaKit", targets: ["CloudQuotaKit"]),
        .executable(name: "VibeToken", targets: ["VibeToken"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.11.1")
    ],
    targets: [
        .target(name: "CloudQuotaKit"),
        .testTarget(name: "CloudQuotaKitTests", dependencies: ["CloudQuotaKit"]),
        .executableTarget(
            name: "VibeToken",
            dependencies: [
                "CloudQuotaKit",
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "Sources/VibeToken",
            exclude: ["Info.plist"],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "VibeTokenTests",
            dependencies: [
                "CloudQuotaKit",
                "VibeToken",
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "Tests/VibeTokenTests"
        )
    ]
)
#endif
