import Darwin
import Foundation
import GatewayCore
import GatewayManagement
import GatewayProtocol

final class ManagementListener: NSObject, NSXPCListenerDelegate, ManagementInterface {
  private let backend: LiveBackend
  private let requirement: String
  private let listener = NSXPCListener(machServiceName: GatewayConstants.managementService)
  init(backend: LiveBackend) throws {
    self.backend = backend
    self.requirement = try GatewayCodeIdentity.requirement(
      for: GatewayCodeIdentity.applicationURL())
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
        response = ManagementReply(result: try await backend.manage(method, params: params))
      } catch { response = ManagementReply(error: .sanitized(error)) }
      if let data = try? JSONEncoder().encode(response) { reply(data) }
    }
  }
}
