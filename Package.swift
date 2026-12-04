// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "ito-runner",
    platforms: [
        .macOS(.v14), .iOS(.v15)
    ],
    products: [
        // Products define the executables and libraries a package produces, making them visible to other packages.
        .library(
            name: "ito-runner",
            targets: ["ito-runner"]
        )
    ],
    dependencies: [
        // AtiinLabs fork of WasmKit: iOS 15 builds, and the upstream fuel/epoch backport the bounded
        // script engine relies on. Its fixes are not tagged.
        .package(
            url: "https://github.com/AtiinLabs/WasmKit.git",
            revision: "708583e7cabc4650a92847911a8cf77081b79bf3"),
        .package(url: "https://github.com/apple/swift-docc-plugin", from: "1.0.0"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.6.0"),
        .package(
            url: "https://github.com/weichsel/ZIPFoundation.git", .upToNextMajor(from: "0.9.0"))
    ],
    targets: [
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .target(
            name: "ito-runner",
            dependencies: [
                .product(name: "WasmKit", package: "WasmKit"),
                .product(name: "WasmParser", package: "WasmKit"),
                .product(name: "SwiftSoup", package: "SwiftSoup"),
                .product(name: "ZIPFoundation", package: "ZIPFoundation")
            ],
            resources: [
                .copy("Resources/QuickJS.wasm"),
                .copy("Resources/QuickJS-NOTICES.txt")
            ]
        ),
        .testTarget(
            name: "ito-runnerTests",
            dependencies: [
                "ito-runner",
                .product(name: "WAT", package: "WasmKit")
            ],
            resources: [.copy("Fixtures")]
        )
    ]
)
