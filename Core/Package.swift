// swift-tools-version:5.9
import PackageDescription

// Platform-neutral logic. Foundation only: no UIKit, CoreLocation or CoreMotion.
let package = Package(
    name: "NaKojaCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NaKojaCore", targets: ["NaKojaCore"])],
    targets: [
        .target(name: "NaKojaCore"),
        .testTarget(name: "NaKojaCoreTests", dependencies: ["NaKojaCore"]),
    ]
)
