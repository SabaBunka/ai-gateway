import GatewayProtocol
import ServiceManagement

public enum MenuBarLoginItemState: String, Codable, Sendable {
  case off, on, requiresApproval, unavailable

  public var registered: Bool { self == .on || self == .requiresApproval }
}

/// 同梱ヘルパーの登録は、親アプリ内で動くサービスから行います。
@MainActor
public enum MenuBarLoginItem {
  private static var service: SMAppService {
    .loginItem(identifier: "com.ai-gateway.menubar")
  }
  public static var state: MenuBarLoginItemState {
    switch service.status {
    case .notRegistered: return .off
    case .enabled: return .on
    case .requiresApproval: return .requiresApproval
    case .notFound: return .unavailable
    @unknown default: return .unavailable
    }
  }
  public static func setEnabled(_ enabled: Bool) async throws -> MenuBarLoginItemState {
    if enabled {
      if !state.registered { try service.register() }
    } else {
      try await service.unregister()
    }
    let result = state
    guard result != .unavailable else {
      throw GatewayError("login_item_unavailable", "同梱のログイン項目を確認できません。")
    }
    return result
  }
}
