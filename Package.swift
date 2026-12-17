// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TaskBoard",
    platforms: [.macOS(.v13)],
    targets: [.executableTarget(name: "TaskBoard", path: "Sources/TaskBoard")]
)
