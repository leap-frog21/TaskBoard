// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GPULight",
    platforms: [.macOS(.v13)],
    targets: [.executableTarget(name: "GPULight", path: "Sources/GPULight")]
)
