import Foundation
import GatewayConfiguration
import GatewayProtocol

public actor ManagementClient {
  private struct Pending {
    let continuation: CheckedContinuation<JSONValue, Error>
    let deadline: Task<Void, Never>
  }
  private var connection: NSXPCConnection?
  private var epoch = UUID()
  private var pending: [UUID: Pending] = [:]
  private let machServiceName: String
  public init(menuBar: Bool = false) {
    machServiceName =
      menuBar
      ? GatewayManagementConstants.menuBarMachServiceName
      : GatewayManagementConstants.machServiceName
  }
  public func setMenuBarLoginItem(enabled: Bool) async throws -> MenuBarLoginItemState {
    try await perform("usageDisplay.loginItem.set", params: .object(["enabled": .bool(enabled)]))
      .decode()
  }
  public func usageDisplaySnapshot() async throws -> UsageDisplaySnapshot {
    try await perform("usageDisplay.snapshot").decode()
  }
  public func usageDisplaySettings() async throws -> UsageDisplaySettings {
    try await perform("usageDisplay.settings").decode()
  }
  public func perform(_ method: String, params: JSONValue = .object([:])) async throws -> JSONValue
  {
    let connection = try connected()
    let id = UUID()
    let payload = try JSONEncoder().encode(params)
    return try await withCheckedThrowingContinuation { continuation in
      let deadline = Task {
        let seconds = method == "oauth.wait" ? 310 : ["health", "status"].contains(method) ? 5 : 40
        do { try await Task.sleep(for: .seconds(seconds)) } catch {
          return
        }
        timedOut(id)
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
    let app = try GatewayCodeIdentity.serviceApplicationURL()
    let requirement = try GatewayCodeIdentity.requirement(
      for: app.appendingPathComponent(
        "Contents/MacOS/\(GatewayManagementConstants.serviceExecutable)"))
    let connection = NSXPCConnection(machServiceName: machServiceName)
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
  private func timedOut(_ id: UUID) {
    guard pending[id] != nil else { return }
    finish(
      id,
      error: GatewayError(
        "management_timeout", "Gatewayサービスから応答がありません。「サービスを停止・解除」してから、再度有効にしてください。"))
    // 応答のない接続を再利用せず、次の操作では新しい接続を張ります。
    invalidated(epoch)
  }
  private func invalidated(_ token: UUID) {
    guard token == epoch else { return }
    epoch = UUID()
    connection?.invalidate()
    connection = nil
    for id in Array(pending.keys) { finish(id, error: .disconnected) }
  }
}
