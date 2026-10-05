import GatewayProtocol

public typealias DeltaHandler = @Sendable (String) async throws -> Void

public protocol GatewayBackend: Sendable {
  func providers() async throws -> [GatewayProvider]
  func generate(_ request: GatewayGeneration, delta: @escaping DeltaHandler) async throws
    -> GatewayCompletion
  func releaseConversation(_ id: String) async
}

extension GatewayBackend {
  public func releaseConversation(_ id: String) async {}
}
