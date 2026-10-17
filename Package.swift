// swift-tools-version: 6.4

// Builds the app's UIKit-free Org logic for macOS so its unit tests run with
// `swift test`, without a simulator or launching the app. The Xcode project
// still owns the app; this package only borrows its sources.

import PackageDescription

let swiftSettings: [SwiftSetting] = [
    // Match the Caprica target's build settings.
    .swiftLanguageMode(.v5),
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility")
]

let package = Package(
    name: "Caprica",
    platforms: [.macOS(.v27)],
    targets: [
        .target(
            name: "Caprica",
            path: "Caprica",
            exclude: ["Assets.xcassets", "Base.lproj", "Info.plist"],
            sources: [
                "FileSearch.swift",
                "OrgBlockParser.swift",
                "OrgConfiguration.swift",
                "OrgEditing.swift",
                "OrgFeatures.swift",
                "OrgFolding.swift",
                "OrgHeading.swift",
                "OrgLinks.swift",
                "OrgReordering.swift",
                "OrgTimestamp.swift",
                "OrgTodoKeywords.swift"
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "CapricaTests",
            dependencies: ["Caprica"],
            path: "CapricaTests",
            swiftSettings: swiftSettings
        )
    ]
)
