import Foundation

public enum GatewayConstants {
  public static let version = 2
  public static let maxFrameBytes = 8 * 1024 * 1024
  public static let maxRequests = 64
  public static let maxConversations = 64
}

public struct GatewayError: Error, Codable, Equatable, Sendable, LocalizedError {
  public let kind: String
  public let message: String
  public var errorDescription: String? { message }
  public init(_ kind: String, _ message: String) {
    self.kind = kind
    self.message = message
  }
  public static let disconnected = Self(
    "disconnected", "AI Gatewayに接続できません。Gatewayの起動と許可状態を確認してください。")
  public static let cancelled = Self("cancelled", "要求をキャンセルしました。")
  public static let invalidParams = Self("invalid_params", "要求の形式または設定が不正です。")
  public static let timeout = Self("timeout", "要求がタイムアウトしました。")

  public static func sanitized(_ error: Error) -> Self {
    if let value = error as? Self { return value }
    if error is CancellationError { return .cancelled }
    if let value = error as? URLError, value.code == .timedOut { return .timeout }
    return Self("upstream_error", "AI処理を完了できませんでした。接続と認証状態を確認してください。")
  }
}

public struct GatewayModel: Codable, Equatable, Sendable, Identifiable {
  public let id: String
  public let name: String
  public let reasoningEfforts: [String]
  public let isDefault: Bool
  public let supportsWebSearch: Bool?
  public init(
    id: String, name: String? = nil, reasoningEfforts: [String] = [], isDefault: Bool = false,
    supportsWebSearch: Bool? = nil
  ) {
    self.id = id
    self.name = name ?? id
    self.reasoningEfforts = reasoningEfforts
    self.isDefault = isDefault
    self.supportsWebSearch = supportsWebSearch
  }
}

public struct GatewayProvider: Codable, Equatable, Sendable, Identifiable {
  public let id: String
  public let name: String
  public var configured: Bool
  public var connected: Bool
  public var enabled: Bool
  public var models: [GatewayModel]
  public var defaultModel: String?
  public var defaultReasoningEffort: String?
  public let supportsOutputLimit: Bool
  public let supportsWebSearch: Bool
  public init(
    id: String, name: String, configured: Bool = false, connected: Bool = false,
    enabled: Bool = true, models: [GatewayModel] = [], defaultModel: String? = nil,
    defaultReasoningEffort: String? = nil, supportsOutputLimit: Bool = true,
    supportsWebSearch: Bool = false
  ) {
    self.id = id
    self.name = name
    self.configured = configured
    self.connected = connected
    self.enabled = enabled
    self.models = models
    self.defaultModel = defaultModel
    self.defaultReasoningEffort = defaultReasoningEffort
    self.supportsOutputLimit = supportsOutputLimit
    self.supportsWebSearch = supportsWebSearch
  }
}

public struct GatewayMessage: Codable, Equatable, Sendable {
  public let role: String
  public let text: String
  public init(role: String, text: String) {
    self.role = role
    self.text = text
  }
}

public struct GatewayUsage: Codable, Equatable, Sendable {
  public let input: Int
  public let cachedInput: Int
  public let output: Int
  public let reasoningOutput: Int
  public let total: Int
  public init(input: Int, cachedInput: Int = 0, output: Int, reasoningOutput: Int = 0, total: Int) {
    self.input = input
    self.cachedInput = cachedInput
    self.output = output
    self.reasoningOutput = reasoningOutput
    self.total = total
  }
}

public struct GatewayGeneration: Codable, Equatable, Sendable {
  public var provider: String
  public var model: String?
  public var reasoningEffort: String?
  public var instructions: String
  public var messages: [GatewayMessage]
  public var maxOutputTokens: Int?
  public var conversationID: String?
  public var maxTurns: Int
  public var stream: Bool
  public var timeoutSeconds: Int
  public var webSearch: Bool
  public init(
    provider: String, model: String? = nil, reasoningEffort: String? = nil,
    instructions: String = "", messages: [GatewayMessage], maxOutputTokens: Int? = nil,
    conversationID: String? = nil, maxTurns: Int = 10, stream: Bool = true,
    timeoutSeconds: Int = 180, webSearch: Bool = false
  ) {
    self.provider = provider
    self.model = model
    self.reasoningEffort = reasoningEffort
    self.instructions = instructions
    self.messages = messages
    self.maxOutputTokens = maxOutputTokens
    self.conversationID = conversationID
    self.maxTurns = maxTurns
    self.stream = stream
    self.timeoutSeconds = timeoutSeconds
    self.webSearch = webSearch
  }
}

public struct GatewayCompletion: Codable, Equatable, Sendable {
  public let text: String
  public let provider: String
  public let authentication: String
  public let model: String
  public let reasoningEffort: String?
  public let usage: GatewayUsage?
  public let webSearch: GatewayWebSearchResult?
  public init(
    text: String, provider: String, authentication: String, model: String,
    reasoningEffort: String? = nil, usage: GatewayUsage? = nil,
    webSearch: GatewayWebSearchResult? = nil
  ) {
    self.text = text
    self.provider = provider
    self.authentication = authentication
    self.model = model
    self.reasoningEffort = reasoningEffort
    self.usage = usage
    self.webSearch = webSearch
  }
}

public struct GatewayEvent: Codable, Equatable, Sendable {
  public let requestID: String
  public let sequence: Int
  public let type: String
  public let text: String?
  public let usage: GatewayUsage?
  public init(
    requestID: String, sequence: Int, type: String, text: String? = nil, usage: GatewayUsage? = nil
  ) {
    self.requestID = requestID
    self.sequence = sequence
    self.type = type
    self.text = text
    self.usage = usage
  }
}
