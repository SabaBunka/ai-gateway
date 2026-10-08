import Foundation
import GatewayProtocol

public final class LiveBackend: GatewayBackend, Sendable {
  public let settings: GatewaySettingsStore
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
    async let a = openai.summary()
    async let b = gemini.summary()
    async let c = codex.summary()
    return try await [c, a, b]
  }
  public func generate(_ request: GatewayGeneration, delta: @escaping DeltaHandler) async throws
    -> GatewayCompletion
  {
    switch request.provider {
    case "openai": return try await openai.generate(request, delta: delta)
    case "gemini": return try await gemini.generate(request, delta: delta)
    case "oauth": return try await codex.generate(request, delta: delta)
    default: throw GatewayError("provider_not_found", "Providerが登録されていません。")
    }
  }
  public func releaseConversation(_ id: String) async { await codex.releaseConversation(id) }
  public func stop() async { await rpc.stop() }

  /// 管理専用の操作です。外部ソケットのDispatcherから呼び出してはいけません。
  public func manage(_ method: String, params: JSONValue) async throws -> JSONValue {
    switch method {
    case "health": return .object(["protocolVersion": .number(Double(GatewayConstants.version))])
    case "status":
      let configuration = await settings.snapshot()
      return .object([
        "providers": try .encode(await providers()),
        "settings": try .encode(configuration),
        "account": await codex.accountInfo(),
        "codexExecutable": .object([
          "configuredPath": .string(configuration.codexPath),
          "resolvedPath": CodexRPCClient.executable(path: configuration.codexPath)
            .map { .string($0.path) } ?? .null,
          "automatic": .bool(configuration.codexPath.nilIfEmpty == nil),
        ]),
      ])
    case "settings.save":
      let value: GatewaySettings = try params.decode()
      guard value.providers.keys.allSatisfy({ ["openai", "gemini", "oauth"].contains($0) }),
        value.codexPath.isEmpty || value.codexPath.hasPrefix("/")
      else { throw GatewayError.invalidParams }
      let old = await settings.snapshot()
      try await settings.save(value)
      if old.codexPath != value.codexPath {
        await rpc.configure(path: value.codexPath)
        await codex.invalidate()
      }
      return .object([:])
    case "credentials.save":
      guard let provider = params["provider"].string, let key = params["apiKey"].string,
        key.utf8.count <= 16384
      else {
        throw GatewayError.invalidParams
      }
      switch provider {
      case "openai": try await openai.saveKey(key)
      case "gemini": try await gemini.saveKey(key)
      default: throw GatewayError.invalidParams
      }
      return .object([:])
    case "provider.refresh":
      switch params["provider"].string {
      case "openai": _ = try await openai.refresh()
      case "gemini": _ = try await gemini.refresh()
      case "oauth": try await codex.refresh()
      default: throw GatewayError.invalidParams
      }
      return .object([:])
    case "oauth.login": return try await codex.login()
    case "oauth.wait":
      guard let id = params["loginID"].string else { throw GatewayError.invalidParams }
      return try await withThrowingTaskGroup(of: JSONValue.self) { group in
        group.addTask {
          try await self.codex.waitForLogin(id)
          return .object([:])
        }
        group.addTask {
          try await Task.sleep(for: .seconds(300))
          await self.codex.cancelLogin(id)
          throw GatewayError.timeout
        }
        defer { group.cancelAll() }
        return try await group.next()!
      }
    case "oauth.cancel":
      guard let id = params["loginID"].string else { throw GatewayError.invalidParams }
      await codex.cancelLogin(id)
      return .object([:])
    case "oauth.logout":
      try await codex.logout()
      return .object([:])
    default: throw GatewayError("method_not_found", "管理操作が登録されていません。")
    }
  }
}
