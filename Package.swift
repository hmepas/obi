// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "obi",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "ObiWMCore",
            path: "Sources/ObiWMCore"
        ),
        .target(
            name: "ObiBorders",
            dependencies: ["ObiWMCore"],
            path: "Sources/ObiBorders",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
            ]
        ),
        .executableTarget(
            name: "obi",
            dependencies: ["ObiWMCore", "ObiBorders"],
            path: "Sources/obi",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("Carbon"),
                .linkedFramework("Network"),
                .linkedFramework("SystemConfiguration"),
            ]
        ),
        .testTarget(
            name: "ObiWMCoreTests",
            dependencies: ["ObiWMCore"],
            path: "Tests/ObiWMCoreTests"
        ),
        .testTarget(
            name: "ObiBordersTests",
            dependencies: ["ObiBorders", "ObiWMCore"],
            path: "Tests/ObiBordersTests"
        ),
    ],
    swiftLanguageVersions: [.v5]
)
