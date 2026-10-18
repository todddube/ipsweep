// swift-tools-version: 6.0
// IPSweep: a native macOS LAN scanner. The scanning engine lives in IPSweepCore so the
// SwiftUI app and the command-line tool share it and it stays testable without a UI.
// IPSweep.xcodeproj (generated from project.yml) builds the same sources in Xcode.
import PackageDescription

let package = Package(
    name: "IPSweep",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "IPSweep", targets: ["IPSweep"]),
        .executable(name: "ipsweep-cli", targets: ["ipsweep-cli"]),
        .library(name: "IPSweepCore", targets: ["IPSweepCore"]),
    ],
    targets: [
        .target(name: "IPSweepCore"),
        .executableTarget(
            name: "IPSweep",
            dependencies: ["IPSweepCore"],
            // The asset catalog is compiled by the Xcode project; `make app` builds the
            // .icns from the same PNGs.
            exclude: ["Assets.xcassets"]
        ),
        .executableTarget(name: "ipsweep-cli", dependencies: ["IPSweepCore"]),
        .testTarget(name: "IPSweepCoreTests", dependencies: ["IPSweepCore"]),
    ]
)
