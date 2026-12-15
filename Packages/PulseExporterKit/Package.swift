// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PulseExporterKit",
    // iOS 26 is the product's floor. macOS 15 is declared only so the platform-neutral core
    // (Foundation, Core Data, CryptoKit, OSLog) can be unit tested with `swift test` on a Mac host.
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "PulseExporterCore", targets: ["PulseExporterCore"])
    ],
    targets: [
        .target(
            name: "PulseExporterCore",
            path: "Sources/PulseExporterCore"
        ),
        .testTarget(
            name: "PulseExporterCoreTests",
            dependencies: ["PulseExporterCore"],
            path: "Tests/PulseExporterCoreTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
