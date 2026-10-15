import GatewayProtocol

public enum GenerationUpdate: Sendable, Equatable {
  case textDelta(String)
  case searchStarted
  case searchCompleted
}

public typealias GenerationUpdateHandler = @Sendable (GenerationUpdate) async throws -> Void

public protocol GatewayBackend: Sendable {
  func providers() async throws -> [GatewayProvider]
  func generate(_ request: GatewayGeneration, update: @escaping GenerationUpdateHandler)
    async throws
    -> GatewayCompletion
  func releaseConversation(_ id: String) async
}

extension GatewayBackend {
  public func releaseConversation(_ id: String) async {}
}
