// swift-tools-version:5.9
import PackageDescription

// A Quick Look extension has no main function of its own: the system's starts it.
let appExtension: [LinkerSetting] = [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain", "-Xlinker", "-application_extension"])]

let package = Package(
    name: "RobotLook",
    platforms: [.macOS(.v14)],
    targets: [
        // Reads robots and draws them. Shared by the app and the Finder preview.
        .target(name: "RobotKit"),
        .executableTarget(name: "RobotLook", dependencies: ["RobotKit"]),
        .executableTarget(name: "Preview", dependencies: ["RobotKit"], linkerSettings: appExtension),
        .testTarget(name: "RobotKitTests", dependencies: ["RobotKit"]),
        .testTarget(name: "RobotLookTests", dependencies: ["RobotLook"]),
    ]
)
