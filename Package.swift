// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Marka",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MarkaCore"),
        .target(name: "MarkaApp", dependencies: ["MarkaCore"]),
        .executableTarget(name: "Marka", dependencies: ["MarkaApp"]),
        // Run with: swift run CoreChecks, swift run AppChecks
        .executableTarget(name: "CoreChecks", dependencies: ["MarkaCore"], path: "Tests/CoreChecks"),
        .executableTarget(name: "AppChecks", dependencies: ["MarkaApp", "MarkaCore"], path: "Tests/AppChecks"),
    ]
)
