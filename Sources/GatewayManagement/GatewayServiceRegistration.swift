import GatewayProtocol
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

  public func ensureReady(health: () async throws -> Void) async throws {
    try await Self.ensureReady(
      status: { self.status }, health: health,
      reregister: {
        // 同期版では解除が完了する前に戻るため、完了を待って起動制約を登録し直します。
        try await self.service.unregister()
        try Task.checkCancellation()
        _ = try self.enable()
      })
  }

  static func ensureReady(
    status: () -> GatewayServiceRegistrationStatus,
    health: () async throws -> Void,
    reregister: () async throws -> Void,
    pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(500)) }
  ) async throws {
    for cycle in 0..<2 {
      for attempt in 0..<3 {
        try Task.checkCancellation()
        guard status() == .enabled else { return }
        do {
          try await health()
          return
        } catch {
          try Task.checkCancellation()
          guard status() == .enabled else { return }
          let failure = GatewayError.sanitized(error)
          guard ["disconnected", "management_timeout"].contains(failure.kind) else { throw error }
          if attempt < 2 {
            try await pause()
          } else if cycle == 1 {
            throw error
          }
        }
      }
      // 登録済みでも古い起動制約で起動できない場合に限り、一度だけ登録を修復します。
      try Task.checkCancellation()
      guard status() == .enabled else { return }
      try await reregister()
    }
  }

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
