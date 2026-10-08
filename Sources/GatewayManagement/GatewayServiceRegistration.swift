import ServiceManagement

public enum GatewayServiceRegistration {
  @MainActor
  public static func enable(_ service: SMAppService) throws -> SMAppService.Status {
    try enable(
      status: { service.status }, register: { try service.register() },
      openSettings: { SMAppService.openSystemSettingsLoginItems() })
  }

  @MainActor
  static func enable(
    status: () -> SMAppService.Status, register: () throws -> Void, openSettings: () -> Void
  ) throws -> SMAppService.Status {
    switch status() {
    case .notRegistered, .notFound:
      // 初回登録前にもnotFoundが返るため、同梱ファイルの欠落とは決めつけません。
      try register()
    case .enabled, .requiresApproval:
      break
    @unknown default:
      try register()
    }
    let current = status()
    if current == .requiresApproval { openSettings() }
    return current
  }
}
