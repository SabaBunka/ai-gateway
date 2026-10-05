public struct ProviderPreferences: Codable, Equatable, Sendable {
  public var enabled = true
  public var model = ""
  public var reasoningEffort = ""
  public init() {}
}

public struct GatewaySettings: Codable, Equatable, Sendable {
  public var codexPath = ""
  public var providers: [String: ProviderPreferences] = [:]
  public init() {}
}
