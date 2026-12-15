// swift-tools-version:5.9
import PackageDescription

// MacPanda is two executables:
//  - MacPanda: the menu-bar app (everything the user sees).
//  - macpanda-battery-helper: an optional root daemon for battery limits below 80%,
//    installed only if the user asks for one. It talks to the battery controller through CSMC.
let package = Package(
    name: "MacPanda",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "MacPanda",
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
            ]
        ),
        .target(name: "CSMC", path: "Sources/CSMC", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(
            name: "macpanda-battery-helper",
            dependencies: ["CSMC"],
            path: "Sources/MacPandaBatteryHelper",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
    ]
)
