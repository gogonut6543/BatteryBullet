// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "BatteryBullet",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "BatteryBulletCore", targets: ["BatteryBulletCore"]),
        .library(name: "BatteryBulletHardware", targets: ["BatteryBulletHardware"]),
        .library(name: "BatteryBulletIPC", targets: ["BatteryBulletIPC"]),
        .library(name: "BatteryBulletIntelligence", targets: ["BatteryBulletIntelligence"]),
        .executable(name: "BatteryBulletApp", targets: ["BatteryBulletApp"]),
        .executable(name: "batterybulletd", targets: ["BatteryBulletDaemon"]),
        .executable(name: "bb", targets: ["BatteryBulletCLI"]),
        .executable(name: "bb-test", targets: ["BatteryBulletSelfTest"])
    ],
    targets: [
        .target(
            name: "CSMCKit",
            path: "Sources/CSMCKit",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Foundation")
            ]
        ),
        .target(
            name: "BatteryBulletCore",
            path: "Sources/BatteryBulletCore"
        ),
        .target(
            name: "BatteryBulletHardware",
            dependencies: ["CSMCKit", "BatteryBulletCore"],
            path: "Sources/BatteryBulletHardware",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("AppKit")
            ]
        ),
        .target(
            name: "BatteryBulletIPC",
            dependencies: ["BatteryBulletCore"],
            path: "Sources/BatteryBulletIPC"
        ),
        .target(
            name: "BatteryBulletIntelligence",
            dependencies: ["BatteryBulletCore", "BatteryBulletHardware", "BatteryBulletIPC"],
            path: "Sources/BatteryBulletIntelligence",
            linkerSettings: [
                .linkedFramework("CoreWLAN"),
                .linkedFramework("EventKit"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "BatteryBulletDaemon",
            dependencies: ["BatteryBulletCore", "BatteryBulletHardware", "BatteryBulletIPC"],
            path: "Sources/BatteryBulletDaemon",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .executableTarget(
            name: "BatteryBulletCLI",
            dependencies: ["BatteryBulletCore", "BatteryBulletHardware", "BatteryBulletIPC", "BatteryBulletIntelligence"],
            path: "Sources/BatteryBulletCLI"
        ),
        .executableTarget(
            name: "BatteryBulletApp",
            dependencies: ["BatteryBulletCore", "BatteryBulletHardware", "BatteryBulletIPC", "BatteryBulletIntelligence"],
            path: "Sources/BatteryBulletApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Charts"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .executableTarget(
            name: "BatteryBulletSelfTest",
            dependencies: ["BatteryBulletCore", "BatteryBulletHardware", "BatteryBulletIPC", "BatteryBulletIntelligence"],
            path: "Sources/BatteryBulletSelfTest"
        )
    ]
)
