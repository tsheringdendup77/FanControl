// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FanControl",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CSMC", linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "SMCKit", dependencies: ["CSMC"]),
        .executableTarget(name: "smcfan", dependencies: ["SMCKit"]),
        .executableTarget(name: "FanControl", dependencies: ["SMCKit"]),
    ]
)
