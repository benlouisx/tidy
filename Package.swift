// swift-tools-version: 6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Tidy",
    platforms: [.macOS("26.0")],
    dependencies: [
        // updates for the direct download: EdDSA-signed, from an appcast on tidy.here
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    ],
    targets: [
        .target(name: "TidyCore", swiftSettings: v5),
        .executableTarget(name: "Tidy", dependencies: ["TidyCore", .product(name: "Sparkle", package: "Sparkle")], swiftSettings: v5),
        .testTarget(name: "TidyCoreTests", dependencies: ["TidyCore"], swiftSettings: v5),
    ]
)
