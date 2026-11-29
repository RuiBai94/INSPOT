// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "InspoAgent",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "InspoAgentKit", targets: ["InspoAgentKit"]),
        .executable(name: "inspo-agent", targets: ["inspo-agent"])
    ],
    dependencies: [
        .package(path: "../InspoCore")
    ],
    targets: [
        .target(
            name: "InspoAgentKit",
            dependencies: [
                .product(name: "InspoCore", package: "InspoCore")
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "inspo-agent",
            dependencies: ["InspoAgentKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "InspoAgentTests",
            dependencies: [
                "InspoAgentKit",
                .product(name: "InspoCore", package: "InspoCore")
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
