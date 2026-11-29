// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "InspoCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "InspoCore", targets: ["InspoCore"])
    ],
    targets: [
        .target(
            name: "InspoCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "InspoCoreTests",
            dependencies: ["InspoCore"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
