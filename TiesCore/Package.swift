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
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.11.0"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.13.0"),
        .package(url: "https://github.com/PhoneNumberKit/PhoneNumberKit.git", from: "5.0.0"),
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
        .testTarget(
            name: "TiesCoreTests",
            dependencies: ["TiesCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
