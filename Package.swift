// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CodeIsland",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "CodeIslandCore",
            path: "Sources/CodeIslandCore"
        ),
        .executableTarget(
            name: "CodeIsland",
            dependencies: ["CodeIslandCore"],
            path: "Sources/CodeIsland",
            resources: [
                .copy("Resources")
            ]
        ),
        .executableTarget(
            name: "codeisland-bridge",
            dependencies: ["CodeIslandCore"],
            path: "Sources/CodeIslandBridge"
        ),
        // The XCTest suites need Xcode's XCTest module, which the
        // command-line tools do not ship. The fork's own tests use Swift
        // Testing instead and run with `swift test` on CLT alone. Restore the
        // two XCTest targets above when building with Xcode.
        .testTarget(
            name: "CodeIslandFocusTests",
            dependencies: ["CodeIsland"],
            path: "Tests/CodeIslandFocusTests"
        ),
    ]
)
