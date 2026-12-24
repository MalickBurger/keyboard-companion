// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PiantorCompanion",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CompanionCore"),
        .executableTarget(name: "PiantorCompanion", dependencies: ["CompanionCore"]),
    ]
)
