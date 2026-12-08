// swift-tools-version: 6.2
import PackageDescription

// Domain and Platform modules run wherever their caller does; UI modules default to
// MainActor.
let common: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
    // Xcode builds a package added with "Add Local…" (XCLocalSwiftPackageReference)
    // with -suppress-warnings, which conflicts with this. App/App.xcodeproj
    // references this folder instead, which Xcode builds with warnings on.
    .treatAllWarnings(as: .error),
]
let ui = common + [.defaultIsolation(MainActor.self)]

let package = Package(
    name: "AppPackage",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        // The one product the Xcode app target links: every module MainApp imports. A new
        // domain's targets join it here, so the Xcode project never changes.
        .library(
            name: "AppModules",
            targets: [
                "AppRoot", "Helper", "Mihomo", "MihomoLive", "Platform", "PlatformLive", "Profiles", "ProfilesLive",
                "Runtime", "RuntimeLive",
            ]),
        // A domain on its own, for an extension or widget that must not link the app.
        .library(name: "PlatformDomain", targets: ["Platform", "PlatformLive"]),
        .library(name: "HelperDomain", targets: ["Helper"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
        .package(url: "https://github.com/jpsim/Yams", exact: "6.3.0"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", exact: "3.1.0"),
    ],
    targets: [
        .target(
            name: "AppRoot",
            dependencies: [
                "SettingsFeature", "SubscriptionsFeature", "MenuBarFeature", "DesignSystem", "Mihomo", "Platform",
                "Profiles", "Runtime", .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
            ],
            resources: [.process("Resources")],
            swiftSettings: ui
        ),
        .target(
            name: "SettingsFeature",
            dependencies: [
                "Platform", "Runtime", "Profiles", "DesignSystem",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
            ],
            path: "Sources/Features/Settings",
            resources: [.process("Resources")],
            swiftSettings: ui
        ),
        // Mew's look: colors, type, sizes and motion from DESIGN.md; knows no domain.
        .target(
            name: "DesignSystem",
            swiftSettings: common
        ),
        .target(
            name: "AppKitBridge",
            path: "Sources/Kits/AppKitBridge",
            swiftSettings: ui
        ),
        .target(
            name: "Platform",
            path: "Sources/Domains/Platform",
            swiftSettings: common
        ),
        .target(
            name: "Mihomo",
            path: "Sources/Domains/Mihomo",
            swiftSettings: common
        ),
        .target(
            name: "MihomoLive",
            dependencies: ["Mihomo"],
            path: "Sources/Domains/MihomoLive",
            swiftSettings: common
        ),
        .target(
            name: "PlatformLive",
            dependencies: ["Platform", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Domains/PlatformLive",
            swiftSettings: common
        ),
        .target(
            name: "Profiles",
            dependencies: [.product(name: "Yams", package: "Yams")],
            path: "Sources/Domains/Profiles",
            swiftSettings: common
        ),
        .target(
            name: "ProfilesLive",
            dependencies: ["Profiles"],
            path: "Sources/Domains/ProfilesLive",
            swiftSettings: common
        ),
        .target(
            name: "Runtime",
            dependencies: ["Mihomo", "Profiles"],
            path: "Sources/Domains/Runtime",
            swiftSettings: common
        ),
        .target(
            name: "Helper",
            path: "Sources/Domains/Helper",
            swiftSettings: common,
            linkerSettings: [.linkedLibrary("bsm")]
        ),
        .target(
            name: "RuntimeLive",
            dependencies: ["Runtime", "Mihomo", "Helper"],
            path: "Sources/Domains/RuntimeLive",
            swiftSettings: common
        ),
        // Ties the core to the app's lifetime; the app bundles it as Contents/Helpers/core-supervisor,
        // built by the core-supervisor target of App/App.xcodeproj from these sources. Here it is
        // built for RuntimeTests.
        .executableTarget(
            name: "CoreSupervisor",
            path: "Sources/CoreSupervisor",
            swiftSettings: common
        ),
        // Root LaunchDaemon helper; the app bundles it as Contents/Helpers/network-helper,
        // built by the network-helper target of App/App.xcodeproj from these sources.
        .executableTarget(
            name: "NetworkHelper",
            dependencies: ["Helper"],
            path: "Sources/NetworkHelper",
            swiftSettings: common
        ),
        // The test targets' view renderer; nothing in the app depends on it.
        .target(
            name: "RenderSupport",
            path: "Tests/RenderSupport",
            swiftSettings: ui
        ),
        .testTarget(
            name: "DesignSystemTests",
            dependencies: ["DesignSystem"],
            swiftSettings: common
        ),
        .testTarget(
            name: "PlatformTests",
            dependencies: ["Platform", "PlatformLive"],
            path: "Tests/Domains/PlatformTests",
            swiftSettings: common
        ),
        // Starts no core under `make test`; `make test-core` runs its contract tests
        // against the pinned one (Tests/AGENTS.md).
        .testTarget(
            name: "MihomoTests",
            dependencies: ["Mihomo", "MihomoLive"],
            path: "Tests/Domains/MihomoTests",
            // Tests read the fixtures through #filePath, where RECORD=1 writes them.
            exclude: ["Fixtures"],
            swiftSettings: common
        ),
        .testTarget(
            name: "ProfilesTests",
            dependencies: ["Profiles", "ProfilesLive", .product(name: "Yams", package: "Yams")],
            path: "Tests/Domains/ProfilesTests",
            swiftSettings: common
        ),
        .testTarget(
            name: "HelperTests",
            dependencies: ["Helper"],
            path: "Tests/Domains/HelperTests",
            swiftSettings: common
        ),
        // Runs the supervisor (built beside the tests) with stand-in cores under `make test`;
        // `make test-core` also runs the pinned core (Tests/AGENTS.md).
        .testTarget(
            name: "RuntimeTests",
            dependencies: ["Runtime", "RuntimeLive", "Mihomo", "MihomoLive", "Profiles", "CoreSupervisor"],
            path: "Tests/Domains/RuntimeTests",
            swiftSettings: common
        ),
        .testTarget(
            name: "SettingsFeatureTests",
            dependencies: [
                "SettingsFeature",
                "Platform",
                "Runtime",
                "Profiles",
                "RenderSupport",
            ],
            path: "Tests/Features/SettingsTests",
            swiftSettings: ui
        ),
        .testTarget(
            name: "AppRootTests",
            dependencies: [
                "AppRoot",
                "Mihomo",
                "RenderSupport",
                "Platform",
                "Profiles",
                "Runtime",
                "SettingsFeature",
                "SubscriptionsFeature",
                "MenuBarFeature",
                "DesignSystem",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
            ],
            path: "Tests/AppRootTests",
            swiftSettings: ui
        ),
        .target(
            name: "SubscriptionsFeature",
            dependencies: ["Profiles", "Platform", "DesignSystem"],
            path: "Sources/Features/Subscriptions",
            resources: [.process("Resources")],
            swiftSettings: ui
        ),
        .testTarget(
            name: "SubscriptionsFeatureTests",
            dependencies: [
                "SubscriptionsFeature",
                "RenderSupport",
                "Profiles",
                "Platform",
            ],
            path: "Tests/Features/SubscriptionsTests",
            swiftSettings: ui
        ),
        .target(
            name: "MenuBarFeature",
            dependencies: [
                "Mihomo",
                "Platform",
                "Profiles",
                "Runtime",
                "DesignSystem",
                "AppKitBridge",
            ],
            path: "Sources/Features/MenuBar",
            resources: [.process("Resources")],
            swiftSettings: ui
        ),
        .testTarget(
            name: "MenuBarFeatureTests",
            dependencies: [
                "MenuBarFeature",
                "RenderSupport",
                "Mihomo",
                "Platform",
                "Profiles",
                "Runtime",
                "DesignSystem",
                "AppKitBridge",
            ],
            path: "Tests/Features/MenuBarTests",
            swiftSettings: ui
        ),
        .testTarget(
            name: "Benchmarks",
            dependencies: ["Mihomo"],
            path: "Tests/Benchmarks",
            swiftSettings: common
        ),
    ]
)
