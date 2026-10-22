import Foundation
import GatewayConfiguration
import GatewayProtocol

public final class LiveBackend: GatewayBackend, Sendable {
  private let settings: GatewaySettingsStore
  private let openai: APIProvider
  private let gemini: APIProvider
  private let codex: CodexProvider
  private let rpc: CodexRPCClient
  public init(settings: GatewaySettingsStore, storage: any CredentialStorage = GatewayKeychain()) {
    self.settings = settings
    self.openai = APIProvider(kind: .openai, storage: storage, settings: settings)
    self.gemini = APIProvider(kind: .gemini, storage: storage, settings: settings)
    self.rpc = CodexRPCClient()
    self.codex = CodexProvider(rpc: rpc, settings: settings)
  }
  /// 起動時の検出はProviderごとに並行し、失敗しても他のProviderを止めません。
  public func discover() async {
    await withTaskGroup(of: Void.self) { group in
      group.addTask { try? await self.codex.refresh() }
      group.addTask {
        if (try? await self.openai.summary().configured) == true {
          _ = try? await self.openai.refresh()
        }
      }
      group.addTask {
        if (try? await self.gemini.summary().configured) == true {
          _ = try? await self.gemini.refresh()
        }
      }
    }
  }
  public func providers() async throws -> [GatewayProvider] {
    try await providerSummaries(includeAllModels: false)
  }
  public func managementProviders() async throws -> [GatewayProvider] {
    try await providerSummaries(includeAllModels: true)
  }
  private func providerSummaries(includeAllModels: Bool) async throws -> [GatewayProvider] {
    async let a = openai.summary(includeAllModels: includeAllModels)
    async let b = gemini.summary(includeAllModels: includeAllModels)
    async let c = codex.summary(includeAllModels: includeAllModels)
    return try await [c, a, b]
  }
  public func generate(_ request: GatewayGeneration, update: @escaping GenerationUpdateHandler)
    async throws
    -> GatewayCompletion
  {
    switch request.provider {
    case "openai": return try await openai.generate(request, update: update)
    case "gemini": return try await gemini.generate(request, update: update)
    case "oauth": return try await codex.generate(request, update: update)
    default: throw GatewayError("provider_not_found", "Providerが登録されていません。")
    }
  }
  public func releaseConversation(_ id: String) async { await codex.releaseConversation(id) }
  public func stop() async { await rpc.stop() }

  public func settingsSnapshot() async -> GatewaySettings { await settings.snapshot() }
  public func usageDisplaySettings() async throws -> UsageDisplaySettings {
    try await settings.usageDisplaySettings()
  }
  public func saveUsageDisplay(_ value: UsageDisplaySettings) async throws {
    try await settings.saveUsageDisplay(value)
  }
  public func readRateLimits() async throws -> JSONValue { try await codex.readRateLimits() }
  public func usageDisplayFormat() async throws -> String {
    try await settings.usageDisplayFormat()
  }
  public func saveUsageDisplayFormat(_ format: String) async throws {
    try await settings.saveUsageDisplayFormat(format)
  }
  public func accountInfo() async -> JSONValue { await codex.accountInfo() }

  public func saveSettings(_ value: GatewaySettings) async throws {
    guard value.providers.keys.allSatisfy({ ["openai", "gemini", "oauth"].contains($0) }),
      value.codexPath.isEmpty || value.codexPath.hasPrefix("/")
    else { throw GatewayError.invalidParams }
    let old = await settings.snapshot()
    try await settings.save(value)
    if old.codexPath != value.codexPath {
      await rpc.configure(path: value.codexPath)
      await codex.invalidate()
    }
  }

  public func saveCredentials(provider: String, key: String) async throws {
    guard key.utf8.count <= 16384 else { throw GatewayError.invalidParams }
    switch provider {
    case "openai": try await openai.saveKey(key)
    case "gemini": try await gemini.saveKey(key)
    default: throw GatewayError.invalidParams
    }
  }

  public func refreshProvider(_ provider: String) async throws {
    switch provider {
    case "openai": _ = try await openai.refresh()
    case "gemini": _ = try await gemini.refresh()
    case "oauth": try await codex.refresh()
    default: throw GatewayError.invalidParams
    }
  }

  public func login() async throws -> JSONValue { try await codex.login() }
  public func waitForLogin(_ id: String) async throws { try await codex.waitForLogin(id) }
  public func cancelLogin(_ id: String) async { await codex.cancelLogin(id) }
  public func logout() async throws { try await codex.logout() }
}
