import Foundation
import GatewayProtocol

public protocol ProviderHTTP: Sendable {
  func json(_ request: URLRequest) async throws -> JSONValue
  func events(_ request: URLRequest, receive: @escaping @Sendable (JSONValue) async throws -> Void)
    async throws
}

public struct SessionHTTP: ProviderHTTP {
  private let session: URLSession
  public init(session: URLSession = URLSession(configuration: .ephemeral)) {
    self.session = session
  }
  public func json(_ request: URLRequest) async throws -> JSONValue {
    let (data, response) = try await session.data(for: request)
    try check(response)
    try Task.checkCancellation()
    guard data.count <= GatewayConstants.maxFrameBytes else {
      throw GatewayError("response_too_large", "上流応答の上限に達しました。")
    }
    return try JSONDecoder().decode(JSONValue.self, from: data)
  }
  public func events(
    _ request: URLRequest, receive: @escaping @Sendable (JSONValue) async throws -> Void
  ) async throws {
    let (bytes, response) = try await session.bytes(for: request)
    defer { bytes.task.cancel() }
    try check(response)
    try await withTaskCancellationHandler {
      var decoder = SSEBytes()
      for try await byte in bytes {
        try Task.checkCancellation()
        if let event = try decoder.feed(byte) { try await receive(event) }
      }
      if let event = try decoder.finish() { try await receive(event) }
    } onCancel: {
      bytes.task.cancel()
    }
  }
  private func check(_ response: URLResponse) throws {
    guard let response = response as? HTTPURLResponse else {
      throw GatewayError("upstream_error", "接続先から有効な応答がありません。")
    }
    switch response.statusCode {
    case 200..<300: return
    case 401, 403:
      throw GatewayError("authentication_required", "認証情報が無効か、利用権限がありません。Gatewayで認証を確認してください。")
    case 429: throw GatewayError("rate_limited", "Providerの利用上限に達しました。時間を置いて再試行してください。")
    case 400: throw GatewayError("unsupported_option", "Providerがモデルまたは生成設定を受け付けませんでした。")
    case 404: throw GatewayError("model_unavailable", "モデルが見つからないか、利用権限がありません。")
    default:
      throw GatewayError("upstream_error", "Providerとの通信に失敗しました（HTTP \(response.statusCode)）。")
    }
  }
}

struct SSERecord {
  private var lines: [String] = []
  private var length = 0
  mutating func feed(_ line: String) throws -> JSONValue? {
    length += line.utf8.count
    guard length <= GatewayConstants.maxFrameBytes else {
      throw GatewayError("response_too_large", "上流イベントの上限に達しました。")
    }
    if line.isEmpty {
      defer {
        lines = []
        length = 0
      }
      guard !lines.isEmpty else { return nil }
      let data = lines.joined(separator: "\n")
      if data == "[DONE]" { return nil }
      return try JSONDecoder().decode(JSONValue.self, from: Data(data.utf8))
    }
    if line.hasPrefix("data:") {
      let value = String(line.dropFirst(5))
      lines.append(value.hasPrefix(" ") ? String(value.dropFirst()) : value)
    }
    return nil
  }
}

/// 空行と分割されたUTF-8を保持してSSEを解析します。
struct SSEBytes {
  private var line = Data()
  private var record = SSERecord()
  mutating func feed(_ byte: UInt8) throws -> JSONValue? {
    if byte == 10 { return try flush() }
    line.append(byte)
    guard line.count <= GatewayConstants.maxFrameBytes else {
      throw GatewayError("response_too_large", "上流イベントの上限に達しました。")
    }
    return nil
  }
  private mutating func flush() throws -> JSONValue? {
    if line.last == 13 { line.removeLast() }
    guard let text = String(data: line, encoding: .utf8) else {
      throw GatewayError("upstream_error", "上流イベントの文字コードが不正です。")
    }
    line.removeAll(keepingCapacity: true)
    return try record.feed(text)
  }
  mutating func finish() throws -> JSONValue? {
    if !line.isEmpty, let event = try flush() { return event }
    return try record.feed("")
  }
}
