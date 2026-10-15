import Foundation
import GatewayProtocol

actor APIResponseAccumulator {
  let kind: APIProvider.Kind
  let update: GenerationUpdateHandler
  var text = ""
  var usage: GatewayUsage?
  var completed = false
  var search = WebSearchMetadata()
  init(kind: APIProvider.Kind, update: @escaping GenerationUpdateHandler) {
    self.kind = kind
    self.update = update
  }
  func receive(_ json: JSONValue) async throws {
    if kind == .openai {
      switch json["type"].string {
      case "response.web_search_call.in_progress":
        search.markSearched()
        try await update(.searchStarted)
      case "response.web_search_call.completed":
        search.markSearched()
        try await update(.searchCompleted)
      case "response.output_text.delta": try await append(json["delta"].string ?? "")
      case "response.completed":
        guard json["response"]["status"].string == "completed" else {
          throw GatewayError("incomplete", "応答が完了しませんでした。")
        }
        if let output = json["response"]["output"].array {
          let finalText = output.filter { $0["type"].string == "message" }
            .flatMap { $0["content"].array ?? [] }
            .filter { $0["type"].string == "output_text" }
            .compactMap { $0["text"].string }.joined()
          guard finalText.utf8.count <= GatewayConstants.maxFrameBytes / 2 else {
            throw GatewayError("response_too_large", "生成テキストの上限に達しました。")
          }
          text = finalText
          search.readOpenAI(output)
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
        let hadSearch = search.searched
        try search.readGemini(first["groundingMetadata"], text: text)
        if search.searched && !hadSearch { try await update(.searchCompleted) }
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
    try await update(.textDelta(value))
  }
  func completion() throws -> (String, GatewayUsage?, GatewayWebSearchResult?) {
    guard completed, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw GatewayError("incomplete", "テキスト応答が完了しませんでした。")
    }
    return (text, usage, search.searched ? search.result : nil)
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
