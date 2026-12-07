// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Qwerky",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "CCore", path: "Sources/CCore"),
        .executableTarget(
            name: "Qwerky",
            dependencies: ["CCore"],
            path: "Sources/Qwerky",
            // The Rust core is built first by scripts/build.sh; this path is relative to the package root.
            linkerSettings: [.unsafeFlags(["-L", "../core/target/release", "-llauncher_core", "-lc++"])]
        ),
    ]
)
