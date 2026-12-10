// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TiesCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TiesCore", targets: ["TiesCore"]),
        // The MCP server (issue #7): a second binary over the same package, so an agent asks
        // the network through exactly the search the app's own ask box runs.
        .executable(name: "ties-mcp", targets: ["ties-mcp"]),
        // Ties Pro: the Polar licence settings and the names of what Pro unlocks, on top of
        // ProKit. Only the app links it; TiesCore and ties-mcp know nothing about licences.
        .library(name: "TiesPro", targets: ["TiesPro"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.11.0"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.13.0"),
        .package(url: "https://github.com/PhoneNumberKit/PhoneNumberKit.git", from: "5.0.0"),
        // Asim's own licence-key package (MIT, no dependencies of its own). Used by TiesPro only.
        .package(url: "https://github.com/1-800-CASUALME/pro-kit", from: "0.1.0"),
    ],
    targets: [
        .target(
            name: "TiesCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                "SwiftSoup",
                "PhoneNumberKit",
            ],
            resources: [.copy("Resources")]
        ),
        .executableTarget(name: "ties-mcp", dependencies: ["TiesCore"]),
        .target(
            name: "TiesPro",
            dependencies: [.product(name: "ProKit", package: "pro-kit")]
        ),
        .testTarget(name: "TiesProTests", dependencies: ["TiesPro"]),
        .testTarget(
            name: "TiesCoreTests",
            dependencies: ["TiesCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
