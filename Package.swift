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
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                "CTxiki"
            ],
            resources: [
                .copy("Resources/QuickJS.wasm"),
                .copy("Resources/QuickJS-NOTICES.txt"),
                .copy("Resources/TXIKI-NOTICES.txt")
            ]
        ),
        // txiki.js (js_runtime_v1): vendored, patched sources, no binary download. The sources under
        // Vendor/txiki are reproduced from upstream by Scripts/update-txiki.sh; see Vendor/txiki/UPSTREAM.
        // The trimmed profile has no network stack of its own, no process, socket, signal, worker,
        // wasm or sqlite modules: requests leave through the host bridge in src/ito.
        .target(
            name: "CTxiki",
            dependencies: ["CTxikiQuickJS", "CTxikiUV", "CTxikiMbedCrypto", "CTxikiAda", "CTxikiMiniz"],
            path: "Vendor/txiki/src",
            exclude: ["js", "bundles/c/stdlib", "bundles/c/internal"],
            publicHeadersPath: "ito/include",
            cSettings: [
                .define("TJS_ITO_EMBED"),
                .define("NDEBUG"),
                .define("MBEDTLS_USER_CONFIG_FILE", to: "\"ito_mbedtls_config.h\""),
                .define("TJS__PLATFORM", to: "\"darwin\"", .when(platforms: [.macOS])),
                .define("TJS__PLATFORM", to: "\"ios\"", .when(platforms: [.iOS])),
                .headerSearchPath(".")
            ],
            linkerSettings: [.linkedLibrary("c++")]
        ),
        .target(
            name: "CTxikiQuickJS",
            path: "Vendor/txiki/deps/quickjs",
            publicHeadersPath: ".",
            cSettings: [
                .define("NDEBUG"), .define("QUICKJS_NG_BUILD"), .define("_GNU_SOURCE")
            ]
        ),
        .target(
            name: "CTxikiUV",
            path: "Vendor/txiki/deps/libuv",
            sources: ["src"],
            publicHeadersPath: "include",
            cSettings: [
                .define("NDEBUG"),
                .define("_DARWIN_UNLIMITED_SELECT", to: "1"),
                .define("_DARWIN_USE_64_BIT_INODE", to: "1"),
                .define("_FILE_OFFSET_BITS", to: "64"),
                .define("_LARGEFILE_SOURCE"),
                .headerSearchPath("src")
            ]
        ),
        .target(
            name: "CTxikiMbedCrypto",
            path: "Vendor/txiki/deps/mbedtls",
            sources: [
                "library",
                "3rdparty/everest/library/everest.c",
                "3rdparty/everest/library/x25519.c",
                "3rdparty/everest/library/Hacl_Curve25519_joined.c",
                "3rdparty/p256-m/p256-m_driver_entrypoints.c",
                "3rdparty/p256-m/p256-m/p256-m.c"
            ],
            publicHeadersPath: "include",
            cSettings: [
                .define("NDEBUG"),
                .define("MBEDTLS_USER_CONFIG_FILE", to: "\"ito_mbedtls_config.h\""),
                .headerSearchPath("library"),
                .headerSearchPath("3rdparty/everest/include"),
                .headerSearchPath("3rdparty/everest/include/everest"),
                .headerSearchPath("3rdparty/everest/include/everest/kremlib"),
                .headerSearchPath("3rdparty/p256-m"),
                .headerSearchPath("3rdparty/p256-m/p256-m")
            ]
        ),
        .target(
            name: "CTxikiAda",
            path: "Vendor/txiki/deps/ada",
            sources: ["ada.cpp"],
            publicHeadersPath: ".",
            cSettings: [.define("NDEBUG")],
            cxxSettings: [.define("NDEBUG")]
        ),
        .target(
            name: "CTxikiMiniz",
            path: "Vendor/txiki/deps/miniz",
            sources: ["miniz.c"],
            publicHeadersPath: ".",
            cSettings: [.define("NDEBUG"), .define("MINIZ_NO_STDIO"), .define("MINIZ_NO_TIME")]
        ),
        .testTarget(
            name: "ito-runnerTests",
            dependencies: [
                "ito-runner",
                .product(name: "WAT", package: "WasmKit")
            ],
            resources: [.copy("Fixtures")]
        )
    ],
    cLanguageStandard: .gnu11,
    cxxLanguageStandard: .gnucxx20
)
