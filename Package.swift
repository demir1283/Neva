// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Neva",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Neva",
            path: "Sources/Neva",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("WebKit"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("JavaScriptCore"),
            ]
        ),
        // `swift test`: the app's pure logic (no network, no window). Run by GitHub
        // Actions on every push; locally it needs Xcode's test tools.
        .testTarget(
            name: "NevaTests",
            dependencies: ["Neva"],
            path: "Tests/NevaTests"
        ),
    ]
)
