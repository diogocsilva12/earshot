// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Earshot",
    platforms: [.macOS("14.2")],
    targets: [
        // Protocol, settings, automation rules and command parsing. No Bluetooth or UI, so all of it is testable.
        .target(name: "EarshotCore"),
        // IOBluetooth and CoreAudio callbacks predate Swift concurrency checking.
        .executableTarget(name: "Earshot", dependencies: ["EarshotCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        // Named apart from the app because the file system ignores case. The bundle ships it as `earshot`.
        .executableTarget(name: "earshotctl", dependencies: ["EarshotCore"]),
        .testTarget(name: "EarshotCoreTests", dependencies: ["EarshotCore"]),
    ]
)
