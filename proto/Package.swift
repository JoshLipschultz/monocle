// swift-tools-version: 6.2
import PackageDescription

// Throwaway prototype for SPEC.md section 9. Plain `swift build -c release`.
let package = Package(
    name: "MonoclePrototype",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "MonoclePrototype", path: "Sources/MonoclePrototype")
    ]
)
