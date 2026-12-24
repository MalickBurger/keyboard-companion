// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "KeyboardCompanion",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CompanionCore"),
        .executableTarget(name: "KeyboardCompanion", dependencies: ["CompanionCore"]),
    ]
)
