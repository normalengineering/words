// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DictKit",
    platforms: [.iOS(.v17), .macOS(.v15)],
    products: [
        .library(name: "DictKit", targets: ["DictKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.20"),
    ],
    targets: [
        .target(
            name: "DictKit",
            dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")],
            linkerSettings: [.linkedLibrary("z"), .linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "DictKitTests",
            dependencies: ["DictKit", .product(name: "ZIPFoundation", package: "ZIPFoundation")]
        ),
    ]
)
