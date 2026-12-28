// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "Lonefile",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "ScanCore", targets: ["ScanCore"]),
    .executable(name: "lonefile", targets: ["lonefile"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2")
  ],
  targets: [
    .target(name: "ScanCore"),
    .executableTarget(
      name: "lonefile",
      dependencies: ["ScanCore", .product(name: "ArgumentParser", package: "swift-argument-parser")]),
    .executableTarget(name: "LonefileApp", dependencies: ["ScanCore"], swiftSettings: [.defaultIsolation(MainActor.self)]),
    .testTarget(name: "ScanCoreTests", dependencies: ["ScanCore"]),
  ]
)
