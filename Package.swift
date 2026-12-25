// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TaskBoard",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "TaskBoardCore", path: "Sources/TaskBoardCore"),
        .executableTarget(name: "TaskBoard", dependencies: ["TaskBoardCore"], path: "Sources/TaskBoard"),
        .testTarget(name: "TaskBoardCoreTests", dependencies: ["TaskBoardCore"], path: "Tests/TaskBoardCoreTests")
    ]
)
