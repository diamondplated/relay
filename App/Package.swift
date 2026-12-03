// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Relay",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Relay", targets: ["Relay"]),
    ],
    targets: [
        // Everything that can be tested without a window: the wire protocol, the
        // helper connection, models, formatting, the Keychain store and the app model.
        .target(
            name: "RelayCore",
            linkerSettings: [
                .linkedFramework("Security"),
                .linkedFramework("LocalAuthentication"),
            ]
        ),
        .executableTarget(
            name: "Relay",
            dependencies: ["RelayCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("QuickLookUI"),
            ]
        ),
        .testTarget(
            name: "RelayCoreTests",
            dependencies: ["RelayCore"]
        ),
    ]
)
