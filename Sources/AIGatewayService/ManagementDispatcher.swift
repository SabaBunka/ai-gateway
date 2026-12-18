import Foundation
import GatewayConfiguration
import GatewayCore
import GatewayManagement
import GatewayNTP
import GatewayProtocol

/// 管理XPCの要求をCoreの操作へ変換します。外部ソケットからは利用しません。
struct ManagementDispatcher: Sendable {
  let backend: LiveBackend
  let discovery: ProviderDiscovery
  var usageDisplay: UsageDisplayController? = nil

  var ntp: NTPServer? = nil

  func perform(_ method: String, params: JSONValue) async throws -> JSONValue {
    switch method {
    case "usageDisplay.format.save":
      guard let format = params["format"].string else { throw GatewayError.invalidParams }
      try await backend.saveUsageDisplayFormat(format)
    case "usageDisplay.settings": return try .encode(await backend.usageDisplaySettings())
    case "usageDisplay.save":
      let value: UsageDisplaySettings = try params.decode()
      try await backend.saveUsageDisplay(value)
    case "usageDisplay.refresh":
      await usageDisplay?.refreshAfterWake()
    case "usageDisplay.snapshot":
      guard let usageDisplay else { throw GatewayError.disconnected }
      var snapshot = try await usageDisplay.snapshot()
      snapshot.format = try await backend.usageDisplayFormat()
      return try .encode(snapshot)
    case "ntp.status":
      guard let ntp else { throw GatewayError.disconnected }
      return try .encode(ntp.snapshot())
    case "health": return .object(["protocolVersion": .number(Double(GatewayConstants.version))])
    case "status":
      let configuration = await backend.settingsSnapshot()
      // 完了後の状態に確認途中のProvider一覧を組み合わせないよう、先に取得します。
      let discoveringProviders = await discovery.isRunning
      return .object([
        "providerDiscoveryInProgress": .bool(discoveringProviders),
        "providers": try .encode(await backend.managementProviders()),
        "credentialStatuses": await backend.credentialStatuses(),
        "settings": try .encode(configuration),
        "account": await backend.accountInfo(),
        "codexExecutable": .object([
          "configuredPath": .string(configuration.codexPath),
          "resolvedPath": CodexRPCClient.executable(path: configuration.codexPath)
            .map { .string($0.path) } ?? .null,
          "automatic": .bool(
            configuration.codexPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
        ]),
      ])
    case "settings.save":
      let value: GatewaySettings = try params.decode()
      guard value.ntp?.isValid != false else { throw GatewayError.invalidParams }
      try await backend.saveSettings(value)
      ntp?.apply(await backend.settingsSnapshot().ntp ?? NTPSettings())
    case "credentials.save":
      guard let provider = params["provider"].string, let key = params["apiKey"].string else {
        throw GatewayError.invalidParams
      }
      try await backend.saveCredentials(provider: provider, key: key)
    case "provider.refresh":
      guard let provider = params["provider"].string else { throw GatewayError.invalidParams }
      try await backend.refreshProvider(provider)
    case "oauth.login": return try await backend.login()
    case "oauth.wait":
      guard let id = params["loginID"].string else { throw GatewayError.invalidParams }
      return try await withThrowingTaskGroup(of: JSONValue.self) { group in
        group.addTask {
          try await backend.waitForLogin(id)
          return .object([:])
        }
        group.addTask {
          try await Task.sleep(for: .seconds(300))
          await backend.cancelLogin(id)
          throw GatewayError.timeout
        }
        defer { group.cancelAll() }
        return try await group.next()!
      }
    case "oauth.cancel":
      guard let id = params["loginID"].string else { throw GatewayError.invalidParams }
      await backend.cancelLogin(id)
    case "oauth.logout": try await backend.logout()
    default: throw GatewayError("method_not_found", "管理操作が登録されていません。")
    }
    return .object([:])
  }
}
