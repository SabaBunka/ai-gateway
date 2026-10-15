import Foundation
import GatewayProtocol
import XCTest

@testable import GatewayCore

private actor Replies {
  var values: [RPCMessage] = []
  func append(_ value: RPCMessage) { values.append(value) }
}
private struct NoBackend: GatewayBackend {
  func providers() async throws -> [GatewayProvider] { [] }
  func generate(_ request: GatewayGeneration, update: @escaping GenerationUpdateHandler)
    async throws
    -> GatewayCompletion
  { throw GatewayError.invalidParams }
}
final class ProtocolBoundaryTests: XCTestCase {
  func test外部ソケットへ管理操作を公開しない() async throws {
    let replies = Replies()
    let session = GatewaySession(backend: NoBackend()) { await replies.append($0) }
    try await session.receive(
      JSONEncoder().encode(
        RPCMessage(
          id: "init", method: "initialize",
          params: .object(["protocolVersion": .number(2), "clientName": "test"]))))
    for method in [
      "credentials.save", "health", "status", "settings.save", "oauth.login", "provider.refresh",
    ] {
      try await session.receive(
        JSONEncoder().encode(RPCMessage(id: method, method: method, params: .object([:]))))
    }
    let values = await replies.values
    XCTAssertEqual(values.first?.result?["protocolVersion"].int, GatewayConstants.version)
    XCTAssertEqual(values.count, 7)
    XCTAssertTrue(values.dropFirst().allSatisfy { $0.error?.data.kind == "method_not_found" })
  }
  func test必須フィールドの欠落は不正要求にする() async throws {
    let replies = Replies()
    let session = GatewaySession(backend: NoBackend()) { await replies.append($0) }
    try await session.receive(
      JSONEncoder().encode(
        RPCMessage(
          id: "init", method: "initialize",
          params: .object(["protocolVersion": .number(2), "clientName": "test"]))))
    try await session.receive(
      JSONEncoder().encode(
        RPCMessage(id: "gen", method: "generate", params: .object(["provider": "openai"]))))
    let values = await replies.values
    XCTAssertEqual(values.last?.error?.data.kind, "invalid_params")
  }
}
