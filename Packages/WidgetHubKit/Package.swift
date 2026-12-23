// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WidgetHubKit",
    platforms: [
        .iOS("26.0"),
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "WidgetHubKit",
            targets: ["HubCore", "TransitDomain", "KrakowTransit", "TransitUI"]
        ),
        .library(name: "HubCore", targets: ["HubCore"]),
        .library(name: "TransitDomain", targets: ["TransitDomain"]),
        .library(name: "KrakowTransit", targets: ["KrakowTransit"]),
        .library(name: "TransitUI", targets: ["TransitUI"]),
    ],
    targets: [
        .target(
            name: "HubCore",
            dependencies: [],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .target(
            name: "TransitDomain",
            dependencies: ["HubCore"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .target(
            name: "KrakowTransit",
            dependencies: ["HubCore", "TransitDomain"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .target(
            name: "TransitUI",
            dependencies: ["HubCore", "TransitDomain"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "WidgetHubKitTests",
            dependencies: ["HubCore", "TransitDomain", "KrakowTransit"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
    ]
)
