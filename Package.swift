// swift-tools-version:5.9
import PackageDescription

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
        )
    ]
)
