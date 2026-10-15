import Darwin
import Foundation
import GatewayCore
import GatewayManagement
import GatewayProtocol

final class ManagementListener: NSObject, NSXPCListenerDelegate, ManagementInterface {
  private let dispatcher: ManagementDispatcher
  private let requirement: String
  private let listener = NSXPCListener(machServiceName: GatewayManagementConstants.machServiceName)
  init(backend: LiveBackend, discovery: ProviderDiscovery) throws {
    self.dispatcher = ManagementDispatcher(backend: backend, discovery: discovery)
    // バンドル全体の解決に依存せず、接続を許可するConsole実行ファイルを明示します。
    self.requirement = try GatewayCodeIdentity.requirement(
      for: GatewayCodeIdentity.applicationURL().appendingPathComponent(
        "Contents/MacOS/\(GatewayManagementConstants.consoleExecutable)"))
    super.init()
    listener.delegate = self
  }
  func start() { listener.resume() }
  func stop() { listener.invalidate() }
  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection)
    -> Bool
  {
    guard connection.effectiveUserIdentifier == getuid() else { return false }
    connection.setCodeSigningRequirement(requirement)
    connection.exportedInterface = NSXPCInterface(with: ManagementInterface.self)
    connection.exportedObject = self
    connection.resume()
    return true
  }
  func perform(_ method: String, payload: Data, reply: @escaping (Data) -> Void) {
    Task {
      let response: ManagementReply
      do {
        guard payload.count <= GatewayConstants.maxFrameBytes else {
          throw GatewayError.invalidParams
        }
        let params = try JSONDecoder().decode(JSONValue.self, from: payload)
        response = ManagementReply(result: try await dispatcher.perform(method, params: params))
      } catch { response = ManagementReply(error: .sanitized(error)) }
      if let data = try? JSONEncoder().encode(response) { reply(data) }
    }
  }
}
