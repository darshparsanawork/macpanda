// swift-tools-version:5.9
import PackageDescription

// MacPanda is three executables:
//  - MacPanda: the menu-bar app (everything the user sees).
//  - macpanda-battery-helper: an optional root daemon for battery limits below 80%,
//    installed only if the user asks for one. It talks to the battery controller through CSMC.
//  - macpanda-statusline: a tiny bridge Claude Code runs as its status line (opt-in, AI Usage).
//  - macpanda-finder: the Finder extension behind "MacPanda ▸" in Finder's right-click menu
//    (packaged as Contents/PlugIns/MacPandaFinder.appex by install.sh).
// PandaSuggest (library) decides which actions fit a set of files; the app and the extension share it.
let package = Package(
    name: "MacPanda",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "MacPanda",
            dependencies: ["PandaSuggest", "CMenuBar"],
            path: "Sources/MacPanda",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("PDFKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("NaturalLanguage"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("FinderSync"),
                .linkedLibrary("sqlite3"),
            ]
        ),
        .target(name: "PandaSuggest", path: "Sources/PandaSuggest"),
        // macOS 27 menu bar visibility (Objective-C so a changed private API can't crash the app).
        .target(name: "CMenuBar", path: "Sources/CMenuBar", linkerSettings: [.linkedFramework("Foundation")]),
        .executableTarget(
            name: "macpanda-finder",
            dependencies: ["PandaSuggest"],
            path: "Sources/MacPandaFinder",
            linkerSettings: [.linkedFramework("FinderSync"), .linkedFramework("AppKit")]
        ),
        .target(name: "CSMC", path: "Sources/CSMC", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(
            name: "macpanda-statusline",
            path: "Sources/MacPandaStatusline"
        ),
        .executableTarget(
            name: "macpanda-battery-helper",
            dependencies: ["CSMC"],
            path: "Sources/MacPandaBatteryHelper",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
    ]
)
