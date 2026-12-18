// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "AIGateway",
  platforms: [.macOS("15.0")],
  products: [
    .library(name: "GatewayClient", targets: ["GatewayClient"]),
    .library(name: "GatewayProtocol", targets: ["GatewayProtocol"]),
    .executable(name: "AIGatewayService", targets: ["AIGatewayService"]),
    .executable(name: "AIGatewayConsole", targets: ["AIGatewayConsole"]),
    .executable(name: "AIGatewayMenuBar", targets: ["AIGatewayMenuBar"]),
    .executable(name: "GatewayExample", targets: ["GatewayExample"]),
  ],
  dependencies: [.package(url: "https://github.com/apple/swift-nio.git", from: "2.85.0")],
  targets: [
    .target(name: "GatewayProtocol"),
    .target(name: "GatewayConfiguration"),
    .target(name: "GatewayNTP", dependencies: ["GatewayConfiguration"]),
    .target(
      name: "GatewayTransport",
      dependencies: [
        "GatewayProtocol", .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOCore", package: "swift-nio"),
      ]),
    .target(name: "GatewayClient", dependencies: ["GatewayProtocol", "GatewayTransport"]),
    .target(
      name: "GatewayCore",
      dependencies: ["GatewayProtocol", "GatewayTransport", "GatewayConfiguration"]),
    .target(name: "GatewayManagement", dependencies: ["GatewayProtocol", "GatewayConfiguration"]),
    .executableTarget(
      name: "AIGatewayService",
      dependencies: ["GatewayNTP", "GatewayCore", "GatewayManagement", "GatewayConfiguration"]),
    .executableTarget(
      name: "AIGatewayConsole",
      dependencies: ["GatewayProtocol", "GatewayManagement", "GatewayConfiguration"]),
    .executableTarget(
      name: "AIGatewayMenuBar",
      dependencies: ["GatewayManagement", "GatewayConfiguration", "GatewayProtocol"]),
    .executableTarget(name: "GatewayExample", dependencies: ["GatewayClient"]),
    .testTarget(
      name: "GatewayTests",
      dependencies: [
        "GatewayNTP", "GatewayCore", "GatewayClient", "GatewayManagement", "GatewayConfiguration",
        "AIGatewayConsole", "AIGatewayService", "AIGatewayMenuBar",
      ]),
  ]
)
