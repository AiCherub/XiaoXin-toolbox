// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ThinkBookToolbox",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "ThinkBookToolbox", targets: ["ThinkBookToolbox"]),
        .executable(name: "tbctl", targets: ["tbctl"]),
    ],
    targets: [
        .target(
            name: "ThinkBookKit",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(name: "ThinkBookToolbox", dependencies: ["ThinkBookKit"]),
        .executableTarget(name: "tbctl", dependencies: ["ThinkBookKit"]),
    ]
)
