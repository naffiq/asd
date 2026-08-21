// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "ASDKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ASDKit", targets: ["ASDApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")
    ],
    targets: [
        // Foundation layer: value types and the seams that make everything else testable.
        // Knows nothing about Claude Code, tmux, GRDB or SwiftUI.
        .target(name: "ASDCore"),

        // Persistence: schema, migrations, DAOs.
        .target(
            name: "ASDData",
            dependencies: ["ASDCore", .product(name: "GRDB", package: "GRDB.swift")]
        ),

        // Everything that knows Claude Code's CLI surface lives here and nowhere else.
        .target(name: "ASDAgent", dependencies: ["ASDCore"]),

        // Background PTY hosting. tmux today, something else tomorrow.
        .target(name: "ASDHost", dependencies: ["ASDCore"]),

        // Everything that knows Jira's REST API. Read-only in v1 (spec §9).
        .target(name: "ASDJira", dependencies: ["ASDCore"]),

        // App-level wiring and view models. The only target that is allowed to know about
        // every other one; the SwiftUI layer above it holds views and nothing else.
        .target(
            name: "ASDApp",
            dependencies: ["ASDCore", "ASDData", "ASDAgent", "ASDHost", "ASDJira"]
        ),

        // Fakes and fixtures shared by every test target.
        .target(
            name: "ASDTestSupport",
            dependencies: ["ASDCore", "ASDData", .product(name: "GRDB", package: "GRDB.swift")]
        ),

        .testTarget(name: "ASDCoreTests", dependencies: ["ASDCore", "ASDTestSupport"]),
        .testTarget(name: "ASDDataTests", dependencies: ["ASDData", "ASDTestSupport"]),
        .testTarget(name: "ASDAgentTests", dependencies: ["ASDAgent", "ASDTestSupport"]),
        .testTarget(name: "ASDHostTests", dependencies: ["ASDHost", "ASDTestSupport"]),
        .testTarget(name: "ASDJiraTests", dependencies: ["ASDJira", "ASDTestSupport"]),
        .testTarget(name: "ASDAppTests", dependencies: ["ASDApp", "ASDTestSupport"]),
    ]
)
