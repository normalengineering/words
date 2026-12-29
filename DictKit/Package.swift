// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DictKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v15)],
    products: [
        .library(name: "DictKit", targets: ["DictKit"]),
        .library(name: "DictKitUI", targets: ["DictKitUI"]),
        .executable(name: "dictkit", targets: ["DictKitCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.20"),
    ],
    targets: [
        .target(
            name: "DictKit",
            dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")],
            resources: [.process("Localizable.xcstrings")],
            linkerSettings: [.linkedLibrary("z"), .linkedLibrary("sqlite3")]
        ),
        .target(
            name: "DictKitUI",
            dependencies: ["DictKit"],
            resources: [.process("Localizable.xcstrings")]
        ),
        .executableTarget(name: "DictKitCLI", dependencies: ["DictKit"]),
        .testTarget(
            name: "DictKitTests",
            dependencies: ["DictKit", "DictKitUI", .product(name: "ZIPFoundation", package: "ZIPFoundation")]
        ),
    ]
)
