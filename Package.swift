// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MailFilter",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "MailFilter", targets: ["MailFilter"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.6.4"),
    ],
    targets: [
        .target(
            name: "MailFilterCore",
            path: "Sources/MailFilterCore",
            // 18h (1.5.24): Swift 6 data-race checking where the filtering logic lives.
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "MailFilterEngine",
            dependencies: ["MailFilterCore"],
            path: "Sources/MailFilterEngine"
        ),
        .executableTarget(
            name: "MailFilter",
            dependencies: [
                "MailFilterCore",
                "MailFilterEngine",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/MailFilter"
        ),
        .testTarget(
            name: "MailFilterCoreTests",
            dependencies: ["MailFilterCore", "MailFilterEngine"],
            path: "Tests/MailFilterCoreTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
