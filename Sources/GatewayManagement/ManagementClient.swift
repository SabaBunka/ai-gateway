import Foundation
import GatewayProtocol

public actor ManagementClient {
  private struct Pending {
    let continuation: CheckedContinuation<JSONValue, Error>
    let deadline: Task<Void, Never>
  }
  private var connection: NSXPCConnection?
  private var epoch = UUID()
  private var pending: [UUID: Pending] = [:]
  public init() {}
  public func perform(_ method: String, params: JSONValue = .object([:])) async throws -> JSONValue
  {
    let connection = try connected()
    let id = UUID()
    let payload = try JSONEncoder().encode(params)
    return try await withCheckedThrowingContinuation { continuation in
      let deadline = Task {
        do { try await Task.sleep(for: .seconds(method == "oauth.wait" ? 310 : 40)) } catch {
          return
        }
        finish(id, error: .timeout)
      }
      pending[id] = Pending(continuation: continuation, deadline: deadline)
      guard
        let proxy = connection.remoteObjectProxyWithErrorHandler({ [weak self] _ in
          Task { await self?.finish(id, error: .disconnected) }
        }) as? ManagementInterface
      else {
        finish(id, error: .disconnected)
        return
      }
      proxy.perform(method, payload: payload) { [weak self] data in
        Task { await self?.received(id, data: data) }
      }
    }
  }
  private func connected() throws -> NSXPCConnection {
    if let connection { return connection }
    let app = try GatewayCodeIdentity.applicationURL()
    let requirement = try GatewayCodeIdentity.requirement(
      for: app.appendingPathComponent("Contents/MacOS/AIGatewayService"))
    let connection = NSXPCConnection(machServiceName: GatewayConstants.managementService)
    connection.remoteObjectInterface = NSXPCInterface(with: ManagementInterface.self)
    connection.setCodeSigningRequirement(requirement)
    let token = epoch
    connection.invalidationHandler = { [weak self] in Task { await self?.invalidated(token) } }
    connection.interruptionHandler = { [weak self] in Task { await self?.invalidated(token) } }
    connection.resume()
    self.connection = connection
    return connection
  }
  private func received(_ id: UUID, data: Data) {
    guard let response = try? JSONDecoder().decode(ManagementReply.self, from: data) else {
      finish(id, error: .disconnected)
      return
    }
    if let error = response.error {
      finish(id, error: error)
    } else if let value = response.result, let operation = pending.removeValue(forKey: id) {
      operation.deadline.cancel()
      operation.continuation.resume(returning: value)
    } else {
      finish(id, error: .disconnected)
    }
  }
  private func finish(_ id: UUID, error: GatewayError) {
    guard let operation = pending.removeValue(forKey: id) else { return }
    operation.deadline.cancel()
    operation.continuation.resume(throwing: error)
  }
  private func invalidated(_ token: UUID) {
    guard token == epoch else { return }
    epoch = UUID()
    connection?.invalidate()
    connection = nil
    for id in Array(pending.keys) { finish(id, error: .disconnected) }
  }
}
