// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SiteDock",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SiteDock", targets: ["SiteDock"])],
    targets: [
        .target(name: "ChromePipe"),
        .target(name: "SiteDockCore", dependencies: ["ChromePipe"]),
        .executableTarget(name: "SiteDock", dependencies: ["SiteDockCore"]),
        .executableTarget(name: "ScannerChecks", dependencies: ["SiteDockCore"]),
        .executableTarget(name: "RunnerChecks", dependencies: ["SiteDockCore"]),
        .executableTarget(name: "CoreChecks", dependencies: ["SiteDockCore"])
    ]
)
