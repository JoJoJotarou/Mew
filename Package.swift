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
        .library(name: "AppModules", targets: ["AppRoot", "Notes", "NotesLive", "Platform", "PlatformLive"]),
        // A domain on its own, for an extension or widget that must not link the app.
        .library(name: "PlatformDomain", targets: ["Platform", "PlatformLive"]),
        .library(name: "NotesDomain", targets: ["Notes", "NotesLive"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0")
    ],
    targets: [
        .target(
            name: "AppRoot",
            dependencies: ["NotesFeature", "SettingsFeature", "Notes", "Platform"],
            resources: [.process("Resources")],
            swiftSettings: ui
        ),
        .target(
            name: "NotesFeature",
            dependencies: ["Notes"],
            path: "Sources/Features/Notes",
            resources: [.process("Resources")],
            swiftSettings: ui
        ),
        .target(
            name: "SettingsFeature",
            dependencies: ["Platform"],
            path: "Sources/Features/Settings",
            resources: [.process("Resources")],
            swiftSettings: ui
        ),
        .target(
            name: "Notes",
            path: "Sources/Domains/Notes",
            swiftSettings: common
        ),
        .target(
            name: "NotesLive",
            dependencies: ["Notes"],
            path: "Sources/Domains/NotesLive",
            swiftSettings: common
        ),
        .target(
            name: "Platform",
            path: "Sources/Domains/Platform",
            swiftSettings: common
        ),
        .target(
            name: "PlatformLive",
            dependencies: ["Platform", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Domains/PlatformLive",
            swiftSettings: common
        ),
        // The test targets' view renderer; nothing in the app depends on it.
        .target(
            name: "RenderSupport",
            path: "Tests/RenderSupport",
            swiftSettings: ui
        ),
        .testTarget(
            name: "NotesTests",
            dependencies: ["Notes", "NotesLive"],
            path: "Tests/Domains/NotesTests",
            swiftSettings: common
        ),
        .testTarget(
            name: "PlatformTests",
            dependencies: ["Platform", "PlatformLive"],
            path: "Tests/Domains/PlatformTests",
            swiftSettings: common
        ),
        .testTarget(
            name: "NotesFeatureTests",
            dependencies: [
                "NotesFeature",
                "Notes",
                "RenderSupport",
            ],
            path: "Tests/Features/NotesTests",
            swiftSettings: ui
        ),
        .testTarget(
            name: "SettingsFeatureTests",
            dependencies: [
                "SettingsFeature",
                "Platform",
                "RenderSupport",
            ],
            path: "Tests/Features/SettingsTests",
            swiftSettings: ui
        ),
        .testTarget(
            name: "AppRootTests",
            dependencies: [
                "AppRoot",
                "Notes",
                "NotesFeature",
                "Platform",
                "SettingsFeature",
            ],
            path: "Tests/AppRootTests",
            swiftSettings: ui
        ),
    ]
)
