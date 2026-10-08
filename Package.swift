// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "AIGateway",
  platforms: [.macOS("15.0")],
  products: [
    .library(name: "GatewayClient", targets: ["GatewayClient"]),
    .library(name: "GatewayProtocol", targets: ["GatewayProtocol"]),
    .executable(name: "AIGatewayService", targets: ["AIGatewayService"]),
    .executable(name: "AIGateway", targets: ["AIGateway"]),
    .executable(name: "GatewayExample", targets: ["GatewayExample"]),
  ],
  dependencies: [.package(url: "https://github.com/apple/swift-nio.git", from: "2.85.0")],
  targets: [
    .target(name: "GatewayProtocol"),
    .target(
      name: "GatewayTransport",
      dependencies: [
        "GatewayProtocol", .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOCore", package: "swift-nio"),
      ]),
    .target(name: "GatewayClient", dependencies: ["GatewayProtocol", "GatewayTransport"]),
    .target(name: "GatewayCore", dependencies: ["GatewayProtocol", "GatewayTransport"]),
    .target(name: "GatewayManagement", dependencies: ["GatewayProtocol"]),
    .executableTarget(
      name: "AIGatewayService", dependencies: ["GatewayCore", "GatewayManagement"]),
    .executableTarget(name: "AIGateway", dependencies: ["GatewayClient", "GatewayManagement"]),
    .executableTarget(name: "GatewayExample", dependencies: ["GatewayClient"]),
    .testTarget(
      name: "GatewayTests",
      dependencies: ["GatewayCore", "GatewayClient", "GatewayManagement", "AIGateway"]),
  ]
)
