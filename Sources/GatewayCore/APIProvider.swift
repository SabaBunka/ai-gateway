import Foundation
import GatewayConfiguration
import GatewayProtocol

public actor APIProvider {
  public enum Kind: String, Sendable { case openai, gemini }
  private let kind: Kind
  private let credentials: ProviderCredentials
  private let http: any ProviderHTTP
  private let settings: GatewaySettingsStore
  private var models: [GatewayModel] = []
  private var verified = false
  private var revision = 0
  private var loading: Task<[GatewayModel], Error>?
  public init(
    kind: Kind, storage: any CredentialStorage, http: any ProviderHTTP = SessionHTTP(),
    settings: GatewaySettingsStore
  ) {
    self.kind = kind
    self.credentials = ProviderCredentials(provider: kind.rawValue, storage: storage)
    self.http = http
    self.settings = settings
  }
  public func summary() async throws -> GatewayProvider {
    let preference = await settings.snapshot().providers[kind.rawValue] ?? ProviderPreferences()
    return GatewayProvider(
      id: kind.rawValue, name: kind == .openai ? "OpenAI API" : "Google Gemini API",
      configured: !(try await credentials.read()).isEmpty, connected: verified,
      enabled: preference.enabled, models: models,
      defaultModel: preference.model.nilIfEmpty ?? models.first?.id,
      defaultReasoningEffort: preference.reasoningEffort.nilIfEmpty)
  }
  public func saveKey(_ value: String) async throws {
    revision += 1
    loading?.cancel()
    loading = nil
    models = []
    verified = false
    try await credentials.save(value)
  }
  public func refresh() async throws -> [GatewayModel] {
    if let loading { return try await loading.value }
    let generation = revision
    let key = try await credentials.read()
    guard generation == revision else { throw GatewayError.cancelled }
    guard !key.isEmpty else {
      throw GatewayError("authentication_required", "GatewayでAPIキーを設定してください。")
    }
    if let loading { return try await loading.value }
    let kind = self.kind
    let http = self.http
    let task = Task { try await Self.fetchModels(kind: kind, key: key, http: http) }
    loading = task
    do {
      let result = try await task.value
      guard generation == revision else { throw GatewayError.cancelled }
      models = result
      verified = true
      loading = nil
      return result
    } catch {
      if generation == revision {
        loading = nil
        verified = false
      }
      throw error
    }
  }
  public func generate(_ request: GatewayGeneration, delta: @escaping DeltaHandler) async throws
    -> GatewayCompletion
  {
    let preference = await settings.snapshot().providers[kind.rawValue] ?? ProviderPreferences()
    guard preference.enabled else { throw GatewayError("provider_disabled", "このProviderは無効です。") }
    let generation = revision
    let key = try await credentials.read()
    guard generation == revision else { throw GatewayError.cancelled }
    guard !key.isEmpty else {
      throw GatewayError("authentication_required", "GatewayでAPIキーを設定してください。")
    }
    var model = request.model?.nilIfEmpty ?? preference.model.nilIfEmpty
    if model == nil {
      if models.isEmpty { _ = try await refresh() }
      model = models.first?.id
    }
    guard generation == revision else { throw GatewayError.cancelled }
    guard let model else { throw GatewayError("model_unavailable", "利用可能なモデルがありません。") }
    let identifier =
      kind == .gemini && model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
    let effort = request.reasoningEffort?.nilIfEmpty ?? preference.reasoningEffort.nilIfEmpty
    if let effort, !effort.isEmpty {
      guard kind == .openai, Self.efforts(identifier).contains(effort) else {
        throw GatewayError("unsupported_option", "このモデルの指定した推論値は対応を確認できません。")
      }
    }
    let accumulator = APIAccumulator(kind: kind, delta: delta)
    let httpRequest = try Self.generationRequest(
      kind: kind, key: key, model: identifier, effort: effort, request: request)
    try await http.events(httpRequest) { value in try await accumulator.receive(value) }
    try Task.checkCancellation()
    guard generation == revision else {
      throw GatewayError("credentials_changed", "認証情報が変更されました。もう一度実行してください。")
    }
    let response = try await accumulator.completion()
    verified = true
    return .init(
      text: response.0, provider: kind.rawValue,
      authentication: kind == .openai ? "OpenAI API Key" : "Google Gemini API Key",
      model: identifier, reasoningEffort: effort, usage: response.1)
  }
  static func efforts(_ model: String) -> [String] {
    ["gpt-5", "gpt-5-mini", "gpt-5-nano"].contains(model)
      ? ["minimal", "low", "medium", "high"] : []
  }
  private static func fetchModels(kind: Kind, key: String, http: any ProviderHTTP) async throws
    -> [GatewayModel]
  {
    var result: [GatewayModel] = []
    var cursor: String?
    var seen = Set<String>()
    repeat {
      let url: URL
      if kind == .openai {
        url = URL(string: "https://api.openai.com/v1/models")!
      } else {
        var components = URLComponents(
          string: "https://generativelanguage.googleapis.com/v1beta/models")!
        components.queryItems = [.init(name: "pageSize", value: "1000")]
        if let cursor { components.queryItems?.append(.init(name: "pageToken", value: cursor)) }
        url = components.url!
      }
      var request = URLRequest(url: url)
      authorize(&request, kind: kind, key: key)
      request.timeoutInterval = 30
      let json = try await http.json(request)
      guard let entries = json[kind == .openai ? "data" : "models"].array else {
        throw GatewayError("upstream_error", "モデル一覧の形式が不正です。")
      }
      for entry in entries {
        if kind == .gemini
          && !(entry["supportedGenerationMethods"].array ?? []).contains(.string("generateContent"))
        {
          continue
        }
        guard let raw = entry[kind == .openai ? "id" : "name"].string else { continue }
        let id = kind == .gemini && raw.hasPrefix("models/") ? String(raw.dropFirst(7)) : raw
        if !id.isEmpty, !result.contains(where: { $0.id == id }) {
          result.append(
            .init(
              id: id, reasoningEfforts: kind == .openai ? efforts(id) : [],
              isDefault: result.isEmpty))
        }
      }
      cursor = kind == .gemini ? json["nextPageToken"].string : nil
      if let cursor, !seen.insert(cursor).inserted {
        throw GatewayError("upstream_error", "モデル一覧の取得を完了できません。")
      }
    } while cursor != nil
    return result
  }
  static func generationRequest(
    kind: Kind, key: String, model: String, effort: String?, request: GatewayGeneration
  ) throws -> URLRequest {
    let url: URL
    var body: [String: JSONValue]
    if kind == .openai {
      url = URL(string: "https://api.openai.com/v1/responses")!
      body = [
        "model": .string(model), "instructions": .string(request.instructions),
        "input": .array(
          request.messages.map { .object(["role": .string($0.role), "content": .string($0.text)]) }),
        "store": .bool(false), "stream": .bool(true),
        "max_output_tokens": .number(Double(request.maxOutputTokens ?? 16384)),
      ]
      if let effort, !effort.isEmpty { body["reasoning"] = .object(["effort": .string(effort)]) }
    } else {
      var allowed = CharacterSet.urlPathAllowed
      allowed.remove(charactersIn: "/?#%")
      guard let encoded = model.addingPercentEncoding(withAllowedCharacters: allowed) else {
        throw GatewayError.invalidParams
      }
      url = URL(
        string:
          "https://generativelanguage.googleapis.com/v1beta/models/\(encoded):streamGenerateContent?alt=sse"
      )!
      body = [
        "contents": .array(
          request.messages.map {
            .object([
              "role": .string($0.role == "assistant" ? "model" : "user"),
              "parts": .array([.object(["text": .string($0.text)])]),
            ])
          }),
        "system_instruction": .object([
          "parts": .array([.object(["text": .string(request.instructions)])])
        ]),
        "generationConfig": .object([
          "maxOutputTokens": .number(Double(request.maxOutputTokens ?? 16384))
        ]),
      ]
    }
    var result = URLRequest(url: url)
    result.httpMethod = "POST"
    result.timeoutInterval = TimeInterval(request.timeoutSeconds)
    authorize(&result, kind: kind, key: key)
    result.setValue("application/json", forHTTPHeaderField: "Content-Type")
    result.httpBody = try JSONEncoder().encode(JSONValue.object(body))
    return result
  }
  private static func authorize(_ request: inout URLRequest, kind: Kind, key: String) {
    request.setValue(
      kind == .openai ? "Bearer \(key)" : key,
      forHTTPHeaderField: kind == .openai ? "Authorization" : "x-goog-api-key")
  }
}

extension String {
  var nilIfEmpty: String? {
    let value = trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
  }
}

private actor APIAccumulator {
  let kind: APIProvider.Kind
  let delta: DeltaHandler
  var text = ""
  var usage: GatewayUsage?
  var completed = false
  init(kind: APIProvider.Kind, delta: @escaping DeltaHandler) {
    self.kind = kind
    self.delta = delta
  }
  func receive(_ json: JSONValue) async throws {
    if kind == .openai {
      switch json["type"].string {
      case "response.output_text.delta": try await append(json["delta"].string ?? "")
      case "response.completed":
        guard json["response"]["status"].string == "completed" else {
          throw GatewayError("incomplete", "応答が完了しませんでした。")
        }
        completed = true
        usage = Self.openAIUsage(json["response"]["usage"])
      case "response.failed", "response.incomplete", "error":
        throw GatewayError("incomplete", "Providerの応答が完了しませんでした。")
      default: break
      }
    } else {
      if json["error"] != .null { throw GatewayError("upstream_error", "Providerが生成を完了できませんでした。") }
      let candidates = json["candidates"].array ?? []
      if let first = candidates.first {
        for part in first["content"]["parts"].array ?? [] where part["thought"].bool != true {
          if let value = part["text"].string { try await append(value) }
        }
        if let finish = first["finishReason"].string {
          guard finish == "STOP" else {
            throw GatewayError("incomplete", "応答が完了しませんでした。")
          }
          completed = true
        }
      }
      if let value = Self.geminiUsage(json["usageMetadata"]) { usage = value }
    }
  }
  private func append(_ value: String) async throws {
    guard text.utf8.count + value.utf8.count <= GatewayConstants.maxFrameBytes / 2 else {
      throw GatewayError("response_too_large", "生成テキストの上限に達しました。")
    }
    text += value
    try await delta(value)
  }
  func completion() throws -> (String, GatewayUsage?) {
    guard completed, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw GatewayError("incomplete", "テキスト応答が完了しませんでした。")
    }
    return (text, usage)
  }
  static func openAIUsage(_ json: JSONValue) -> GatewayUsage? {
    guard let input = json["input_tokens"].int, let output = json["output_tokens"].int,
      let total = json["total_tokens"].int
    else { return nil }
    return .init(
      input: input, cachedInput: json["input_tokens_details"]["cached_tokens"].int ?? 0,
      output: output, reasoningOutput: json["output_tokens_details"]["reasoning_tokens"].int ?? 0,
      total: total)
  }
  static func geminiUsage(_ json: JSONValue) -> GatewayUsage? {
    guard let input = json["promptTokenCount"].int, let output = json["candidatesTokenCount"].int,
      let total = json["totalTokenCount"].int
    else { return nil }
    return .init(
      input: input, cachedInput: json["cachedContentTokenCount"].int ?? 0,
      output: output, reasoningOutput: json["thoughtsTokenCount"].int ?? 0, total: total)
  }
}
