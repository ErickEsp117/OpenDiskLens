// swift-tools-version: 6.2
// OpenDiskLens — deep disk analyzer + app uninstaller for macOS.
//
// Built with Command Line Tools only (no Xcode). See Makefile / scripts/bundle.sh
// for how the .app bundle is assembled around the SwiftPM executable.
import PackageDescription

let package = Package(
    name: "OpenDiskLens",
    platforms: [
        // The 26.1 SDK's real floor is 10.13; .v14 keeps us above the
        // concurrency back-deploy shim (12.0) with no penalty. Liquid Glass
        // comes from the SDK we build against, not the deployment target.
        .macOS(.v14)
    ],
    products: [
        .executable(name: "OpenDiskLens", targets: ["OpenDiskLensApp"]),
        .library(name: "OpenDiskLensCore", targets: ["OpenDiskLensCore"]),
    ],
    targets: [
        // Scan + clean + uninstall engines. Pure Foundation, no AppKit/SwiftUI.
        // Deliberately NOT MainActor-isolated: this runs on dedicated threads.
        .target(
            name: "OpenDiskLensCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),

        // All SwiftUI views. MainActor by default.
        .target(
            name: "OpenDiskLensUI",
            dependencies: ["OpenDiskLensCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .defaultIsolation(MainActor.self),
            ]
        ),

        // Thin shim: EXACTLY ONE FILE, no @main anywhere, so we never depend on
        // SwiftPM injecting -parse-as-library.
        .executableTarget(
            name: "OpenDiskLensApp",
            dependencies: ["OpenDiskLensCore", "OpenDiskLensUI"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .defaultIsolation(MainActor.self),
            ]
        ),

        // Headless CLI used to validate scan totals against du(1).
        .executableTarget(
            name: "opendisklens-scan",
            dependencies: ["OpenDiskLensCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),

        // swift-testing only — XCTest.framework does not exist in CLT.
        .testTarget(
            name: "OpenDiskLensCoreTests",
            dependencies: ["OpenDiskLensCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
