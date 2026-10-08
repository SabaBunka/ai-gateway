import ServiceManagement

public enum GatewayServiceConnectionState: Sendable {
  case unconfirmed
  case connecting
  case connected
  case failed

  public func description(registration: SMAppService.Status) -> String {
    switch registration {
    case .enabled:
      switch self {
      case .unconfirmed: return "登録済み（接続未確認）"
      case .connecting: return "登録済み・接続確認中"
      case .connected: return "稼働中"
      case .failed: return "登録済み・接続失敗"
      }
    case .requiresApproval: return "システム設定で許可が必要です"
    case .notRegistered: return "未登録"
    case .notFound: return "登録情報なし（有効化で確認）"
    @unknown default: return "状態不明"
    }
  }
}
