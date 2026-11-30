// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CiruFanControl",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "CiruFanControl", targets: ["MenuBarApp"]),
        .executable(name: "ciru-fan-ctrl", targets: ["FanCLI"])
    ],
    targets: [
        .target(name: "CSMC", linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "FanWire"),
        .target(name: "FanCore", dependencies: ["CSMC", "FanWire"]),
        .target(name: "FanService", dependencies: ["FanWire", "FanCore"]),
        .executableTarget(name: "FanCLI", dependencies: ["FanWire", "FanCore", "FanService"]),
        .executableTarget(name: "MenuBarApp", dependencies: ["FanWire", "FanCore"]),
        .testTarget(name: "FanCoreTests", dependencies: ["FanCore", "CSMC", "FanWire"]),
        .testTarget(name: "FanServiceTests", dependencies: ["FanService", "FanWire", "FanCore"]),
        .testTarget(name: "FanWireTests", dependencies: ["FanWire"])
    ]
)
