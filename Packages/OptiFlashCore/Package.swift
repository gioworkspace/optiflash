// swift-tools-version: 5.9
// OptiFlashCore: platform-independent protocol, signal processing, scheduling,
// verification and export logic. Foundation + Dispatch only, so it builds and
// tests with `swift test` on macOS (and on Linux with a Swift toolchain).
import PackageDescription

let package = Package(
    name: "OptiFlashCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "OptiFlashCore", targets: ["OptiFlashCore"])
    ],
    targets: [
        .target(name: "OptiFlashCore"),
        .testTarget(
            name: "OptiFlashCoreTests",
            dependencies: ["OptiFlashCore"],
            resources: [.copy("Fixtures")]
        )
    ]
)
