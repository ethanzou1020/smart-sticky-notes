// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SmartSticky",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SmartStickyCore", targets: ["SmartStickyCore"]),
        .executable(name: "SmartSticky", targets: ["SmartSticky"]),
        .executable(name: "SmartStickyChecks", targets: ["SmartStickyChecks"])
    ],
    dependencies: [
        // Pinned: 2.x/3.x use SwiftUI macros whose plugin is only shipped with
        // full Xcode. 1.10 is pure source and works with Command Line Tools.
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts.git", exact: "1.10.0"),
        .package(url: "https://github.com/CoreOffice/CoreXLSX.git", exact: "0.14.2")
    ],
    targets: [
        .target(
            name: "SmartStickyCore",
            dependencies: [
                .product(name: "CoreXLSX", package: "CoreXLSX")
            ],
            exclude: ["Resources"]
        ),
        .executableTarget(
            name: "SmartSticky",
            dependencies: [
                "SmartStickyCore",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts")
            ]
        ),
        .executableTarget(
            name: "SmartStickyChecks",
            dependencies: ["SmartStickyCore"],
            path: "Sources/SmartStickyChecks"
        )
    ]
)
