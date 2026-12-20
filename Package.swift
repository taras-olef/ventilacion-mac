// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Brisa",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "brisa", targets: ["brisa"]),
        .executable(name: "brisad", targets: ["brisad"]),
        .executable(name: "BrisaApp", targets: ["BrisaApp"]),
        .library(name: "BrisaKit", targets: ["BrisaKit"]),
    ],
    targets: [
        // Pure Swift: models, config, SMC codecs, control engine, IPC messages.
        // No IOKit, so it is fully unit-testable.
        .target(name: "BrisaKit"),

        // Tiny C shim: exact SMC IPC struct layout + private HID temperature reader.
        .target(
            name: "CBrisa",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
            ]
        ),

        // macOS hardware access: AppleSMC, fans, sensors, battery, power events, sockets.
        .target(
            name: "BrisaHardware",
            dependencies: ["BrisaKit", "CBrisa"],
            linkerSettings: [.linkedFramework("IOKit")]
        ),

        // Privileged daemon (runs as root via launchd) that owns the control loop.
        .executableTarget(name: "brisad", dependencies: ["BrisaKit", "BrisaHardware"]),

        // Command line interface.
        .executableTarget(name: "brisa", dependencies: ["BrisaKit", "BrisaHardware"]),

        // Menu bar app (SwiftUI).
        .executableTarget(name: "BrisaApp", dependencies: ["BrisaKit", "BrisaHardware"]),

        .testTarget(name: "BrisaKitTests", dependencies: ["BrisaKit"]),
    ]
)
