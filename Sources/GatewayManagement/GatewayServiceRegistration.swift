import ServiceManagement

public enum GatewayServiceRegistrationStatus: Sendable {
  case notRegistered
  case enabled
  case requiresApproval
  case notFound
  case unknown
}

@MainActor
public final class GatewayServiceRegistration {
  private let service = SMAppService.agent(plistName: GatewayManagementConstants.servicePlistName)
  public init() {}

  public var status: GatewayServiceRegistrationStatus {
    switch service.status {
    case .notRegistered: return .notRegistered
    case .enabled: return .enabled
    case .requiresApproval: return .requiresApproval
    case .notFound: return .notFound
    @unknown default: return .unknown
    }
  }

  public func enable() throws -> GatewayServiceRegistrationStatus {
    try Self.enable(
      status: { self.status }, register: { try self.service.register() },
      openSettings: { Self.openSystemSettings() })
  }

  public func disable() throws { try service.unregister() }

  public static func openSystemSettings() {
    SMAppService.openSystemSettingsLoginItems()
  }

  static func enable(
    status: () -> GatewayServiceRegistrationStatus, register: () throws -> Void,
    openSettings: () -> Void
  ) throws -> GatewayServiceRegistrationStatus {
    switch status() {
    case .notRegistered, .notFound:
      // 初回登録前にもnotFoundが返るため、同梱ファイルの欠落とは決めつけません。
      try register()
    case .enabled, .requiresApproval:
      break
    case .unknown:
      try register()
    }
    let current = status()
    if current == .requiresApproval { openSettings() }
    return current
  }
}
