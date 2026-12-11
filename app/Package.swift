// swift-tools-version:6.0
import Foundation
import PackageDescription

// scripts/build.sh sets QWERKY_CORE_LIB to the folder holding the arm64 and x86_64 core joined with lipo; every other build
// (swift test, a plain swift build) links the host's own library from the core's default release folder.
let coreLib = ProcessInfo.processInfo.environment["QWERKY_CORE_LIB"] ?? "../core/target/release"

let package = Package(
    name: "Qwerky",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "CCore", path: "Sources/CCore"),
        .executableTarget(
            name: "Qwerky",
            dependencies: ["CCore"],
            path: "Sources/Qwerky",
            // The Rust core is built first by scripts/build.sh; a relative path is relative to the package root.
            linkerSettings: [.unsafeFlags(["-L", coreLib, "-llauncher_core", "-lc++"])]
        ),
        // XCTest cases for the app's pure logic; run by `swift test` after the Rust core is built (scripts/test.sh).
        .testTarget(
            name: "QwerkyTests",
            dependencies: ["Qwerky"],
            path: "Tests/QwerkyTests"
        ),
    ]
)
