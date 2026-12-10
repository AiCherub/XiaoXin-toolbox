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
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices"),
            ]
        ),
        .target(name: "CSpeakerDSP"),
        .target(
            name: "ThinkBookAudio",
            dependencies: ["CSpeakerDSP"],
            linkerSettings: [.linkedFramework("CoreAudio")]
        ),
        .executableTarget(name: "ThinkBookToolbox", dependencies: ["ThinkBookKit", "ThinkBookAudio"]),
        .executableTarget(name: "tbctl", dependencies: ["ThinkBookKit"]),
    ]
)
