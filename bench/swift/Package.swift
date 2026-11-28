// swift-tools-version: 6.2
import PackageDescription
import Foundation

// QUILL_BENCH_MODE selects separately labelled builds:
//   (unset)      plain `swift build -c release`           (-O, whole-module)
//   ounchecked   adds -Ounchecked
//   native       adds -Xcc -mcpu=native -Xllvm -mcpu=native
let mode = ProcessInfo.processInfo.environment["QUILL_BENCH_MODE"] ?? ""
var settings: [SwiftSetting] = []
switch mode {
case "ounchecked":
    settings = [.unsafeFlags(["-Ounchecked"]), .define("BUILD_OUNCHECKED")]
case "native":
    settings = [.unsafeFlags(["-Xcc", "-mcpu=native", "-Xllvm", "-mcpu=native"]), .define("BUILD_NATIVE")]
default:
    break
}

let package = Package(
    name: "qbench",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "qbench", path: "Sources/qbench", swiftSettings: settings)
    ]
)
