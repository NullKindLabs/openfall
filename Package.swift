// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "Openfall", platforms: [.macOS(.v26)], targets: [
    .target(name: "OpenfallCore"),
    .executableTarget(name: "Openfall", dependencies: ["OpenfallCore"]),
    .executableTarget(name: "OpenfallChecks", dependencies: ["OpenfallCore"], path: "Tests/OpenfallCoreTests")
])
