// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ScrollCore",
    platforms: [.macOS(.v26)],
    products: [.library(name: "ScrollCore", targets: ["ScrollCore"])],
    targets: [
        .target(name: "ScrollCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "ScrollCoreTests", dependencies: ["ScrollCore"]),
    ]
)
