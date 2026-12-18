public struct ProviderPreferences: Codable, Equatable, Sendable {
  public var enabled = true
  /// 指定のないモデルは公開します。
  public var modelVisibility: [String: Bool]?
  public var model = ""
  public var reasoningEffort = ""
  public init() {}
}

public struct GatewaySettings: Codable, Equatable, Sendable {
  public var ntp: NTPSettings?
  public var codexPath = ""
  public var providers: [String: ProviderPreferences] = [:]
  public init() {}
}
