// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HelioKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "HelioLanguage", targets: ["HelioLanguage"]),
        .library(name: "HelioProtocol", targets: ["HelioProtocol"]),
        .library(name: "HelioBLE", targets: ["HelioBLE"]),
        .library(name: "HelioStore", targets: ["HelioStore"]),
        .library(name: "HelioAnalytics", targets: ["HelioAnalytics"]),
        .library(name: "HelioSync", targets: ["HelioSync"]),
        .library(name: "HelioDemo", targets: ["HelioDemo"]),
        .executable(name: "helio-probe", targets: ["helio-probe"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")
    ],
    targets: [
        // Polish or English, for every target with text for the user.
        .target(name: "HelioLanguage"),
        .target(name: "HelioProtocol", dependencies: ["HelioLanguage"]),
        .target(name: "HelioBLE", dependencies: ["HelioProtocol", "HelioLanguage"]),
        .target(
            name: "HelioStore",
            dependencies: ["HelioProtocol", "HelioLanguage", .product(name: "GRDB", package: "GRDB.swift")]
        ),
        .target(name: "HelioAnalytics", dependencies: ["HelioLanguage"]),
        .target(name: "HelioSync", dependencies: ["HelioProtocol", "HelioStore", "HelioAnalytics"]),
        // Sample data for looking at the app without a strap.
        .target(name: "HelioDemo", dependencies: ["HelioProtocol", "HelioStore", "HelioSync", "HelioLanguage"]),
        .executableTarget(name: "helio-probe", dependencies: ["HelioProtocol", "HelioBLE"]),
        .testTarget(
            name: "HelioProbeTests", dependencies: ["helio-probe", "HelioBLE", "HelioProtocol", "HelioTestSupport"]),
        // Simulated strap and test clock, shared by test targets. Uses @testable imports, so it only builds in
        // debug, and no product contains it.
        .target(
            name: "HelioTestSupport", dependencies: ["HelioProtocol", "HelioLanguage"], path: "Tests/HelioTestSupport"),
        .testTarget(name: "HelioLanguageTests", dependencies: ["HelioLanguage", "HelioTestSupport"]),
        .testTarget(name: "HelioProtocolTests", dependencies: ["HelioProtocol", "HelioLanguage", "HelioTestSupport"]),
        .testTarget(
            name: "HelioBLETests", dependencies: ["HelioBLE", "HelioLanguage", "HelioProtocol", "HelioTestSupport"]),
        .testTarget(
            name: "HelioAnalyticsTests", dependencies: ["HelioAnalytics", "HelioLanguage", "HelioTestSupport"]),
        .testTarget(
            name: "HelioStoreTests",
            dependencies: [
                "HelioStore", "HelioProtocol", "HelioLanguage", "HelioTestSupport",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(
            name: "HelioDemoTests",
            dependencies: [
                "HelioDemo", "HelioAnalytics", "HelioLanguage", "HelioProtocol", "HelioStore", "HelioSync",
                "HelioTestSupport",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(
            name: "HelioSyncTests",
            dependencies: [
                "HelioSync", "HelioStore", "HelioAnalytics", "HelioLanguage", "HelioProtocol", "HelioTestSupport",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
