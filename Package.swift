// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "SafeStorageCleaner",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-testing", from: "0.10.0")
    ],
    targets: [
        .target(
            name: "SafeStorageCore",
            resources: [
                .copy("Resources/rules.json"), .copy("Resources/denylist.json"),
                .copy("Resources/sweeps.json"),
            ]
        ),
        .executableTarget(
            name: "SafeStorageApp",
            dependencies: ["SafeStorageCore"]
        ),
        .testTarget(
            name: "SafeStorageCoreTests",
            dependencies: ["SafeStorageCore", .product(name: "Testing", package: "swift-testing")]
        ),
    ]
)
