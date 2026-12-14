// swift-tools-version:6.0
// The native macOS app. The interface is SwiftUI; the work is done by the Go
// engine (cmd/songbindle-core), which build.sh puts inside Songbindle.app.
import PackageDescription

let package = Package(
    name: "Songbindle",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Songbindle",
            path: "Sources/Songbindle",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
