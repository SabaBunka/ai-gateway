import Darwin
import Foundation
import GatewayCore
import GatewayManagement
import GatewayNTP
import GatewayProtocol

final class ManagementListener: NSObject, NSXPCListenerDelegate, ManagementInterface {
  private let dispatcher: ManagementDispatcher
  private let requirement: String
  private let listener: NSXPCListener
  private let menuBar: Bool
  init(
    backend: LiveBackend, discovery: ProviderDiscovery, usageDisplay: UsageDisplayController,
    ntp: NTPServer? = nil, menuBar: Bool = false
  ) throws {
    self.menuBar = menuBar
    self.listener = NSXPCListener(
      machServiceName: menuBar
        ? GatewayManagementConstants.menuBarMachServiceName
        : GatewayManagementConstants.machServiceName)
    self.dispatcher = ManagementDispatcher(
      backend: backend, discovery: discovery, usageDisplay: usageDisplay, ntp: ntp)
    // バンドル全体の解決に依存せず、接続を許可するUI実行ファイルを窓口ごとに指定します。
    self.requirement = try GatewayCodeIdentity.requirement(
      for: GatewayCodeIdentity.applicationURL().appendingPathComponent(
        menuBar
          ? GatewayManagementConstants.menuBarRelativePath
          : "Contents/MacOS/\(GatewayManagementConstants.consoleExecutable)"))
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
        guard
          !menuBar
            || [
              "usageDisplay.snapshot", "usageDisplay.save", "usageDisplay.refresh",
              "usageDisplay.format.save",
            ].contains(
              method)
        else {
          throw GatewayError("method_not_found", "表示アプリからはこの操作を利用できません。")
        }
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
