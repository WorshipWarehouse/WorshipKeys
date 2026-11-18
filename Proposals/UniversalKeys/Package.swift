// swift-tools-version: 5.7
import PackageDescription
let package = Package(name: "UniversalKeysFoundation", platforms: [.macOS(.v13), .iOS(.v16)], products: [.library(name: "UniversalKeysModel", targets: ["UniversalKeysModel"])], targets: [.target(name: "UniversalKeysModel"), .testTarget(name: "UniversalKeysModelTests", dependencies: ["UniversalKeysModel"])])
