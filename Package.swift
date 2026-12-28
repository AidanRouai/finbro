// swift-tools-version:6.0
import PackageDescription

let settings: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "finbro",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "FinbroCore", swiftSettings: settings),
        .executableTarget(name: "finbro", dependencies: ["FinbroCore"], swiftSettings: settings),
        // XCTest and Swift Testing need full Xcode, so the checks are a plain program.
        .executableTarget(name: "finbro-check", dependencies: ["FinbroCore"], swiftSettings: settings),
    ]
)
