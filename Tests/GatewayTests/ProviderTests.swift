import Foundation
import GatewayProtocol
import XCTest

@testable import GatewayCore

private final class MemoryCredentials: CredentialStorage, @unchecked Sendable {
  private let lock = NSLock()
  private var keys = ["openai": "test-secret", "gemini": "google-secret"]
  func read(provider: String) throws -> String {
    lock.lock()
    defer { lock.unlock() }
    return keys[provider] ?? ""
  }
  func save(provider: String, value: String) throws {
    lock.lock()
    defer { lock.unlock() }
    keys[provider] = value
  }
}

private actor FixtureHTTP: ProviderHTTP {
  var requests: [URLRequest] = []
  let kind: APIProvider.Kind
  let incomplete: Bool
  let hold: Bool
  var paused: CheckedContinuation<Void, Never>?
  func resumeEvents() {
    paused?.resume()
    paused = nil
  }
  init(kind: APIProvider.Kind, incomplete: Bool = false, hold: Bool = false) {
    self.kind = kind
    self.incomplete = incomplete
    self.hold = hold
  }
  func json(_ request: URLRequest) async throws -> JSONValue {
    requests.append(request)
    return kind == .openai
      ? .object(["data": .array([.object(["id": "gpt-5-mini"])])])
      : .object([
        "models": .array([
          .object([
            "name": "models/gemini-test", "supportedGenerationMethods": .array(["generateContent"]),
          ])
        ])
      ])
  }
  func events(_ request: URLRequest, receive: @escaping @Sendable (JSONValue) async throws -> Void)
    async throws
  {
    requests.append(request)
    if hold { await withCheckedContinuation { paused = $0 } }
    try await Task.sleep(for: .milliseconds(30))
    if kind == .openai {
      try await receive(.object(["type": "response.output_text.delta", "delta": "応答"]))
      if !incomplete {
        try await receive(
          .object([
            "type": "response.completed",
            "response": .object([
              "status": "completed",
              "usage": .object([
                "input_tokens": .number(5), "output_tokens": .number(2), "total_tokens": .number(7),
              ]),
            ]),
          ]))
      }
    } else {
      try await receive(
        .object([
          "candidates": .array([
            .object([
              "content": .object([
                "parts": .array([
                  .object(["text": "秘密の思考", "thought": .bool(true)]), .object(["text": "応答"]),
                ])
              ]),
              "finishReason": "STOP",
            ])
          ]),
          "usageMetadata": .object([
            "promptTokenCount": .number(5), "candidatesTokenCount": .number(2),
            "totalTokenCount": .number(7),
          ]),
        ]))
    }
  }
}

final class ProviderTests: XCTestCase {
  func test両ProviderがstreamとUsageを変換し認証情報を返さない() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .appendingPathComponent("settings.json")
    let settings = try GatewaySettingsStore(url: url)
    for kind in [APIProvider.Kind.openai, .gemini] {
      let http = FixtureHTTP(kind: kind)
      let provider = APIProvider(
        kind: kind, storage: MemoryCredentials(), http: http, settings: settings)
      let output = try await provider.generate(
        .init(provider: kind.rawValue, messages: [.init(role: "user", text: "入力")])
      ) { _ in }
      XCTAssertEqual(output.text, "応答")
      XCTAssertEqual(output.usage?.total, 7)
      let encoded = String(decoding: try JSONEncoder().encode(output), as: UTF8.self)
      XCTAssertFalse(encoded.contains("test-secret"))
      XCTAssertFalse(encoded.contains("google-secret"))
      let requests = await http.requests
      XCTAssertEqual(requests.count, 2)
      let body = try JSONDecoder().decode(JSONValue.self, from: requests[1].httpBody!)
      if kind == .openai {
        XCTAssertEqual(body["stream"].bool, true)
        XCTAssertEqual(body["store"].bool, false)
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer test-secret")
      } else {
        XCTAssertTrue(requests[1].url!.absoluteString.contains("streamGenerateContent?alt=sse"))
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "x-goog-api-key"), "google-secret")
      }
    }
  }
  func test途中切断を成功として返さない() async throws {
    let settings = try GatewaySettingsStore(
      url: URL(fileURLWithPath: "/private/tmp/ag-unused-\(UUID().uuidString).json"))
    let provider = APIProvider(
      kind: .openai, storage: MemoryCredentials(),
      http: FixtureHTTP(kind: .openai, incomplete: true), settings: settings)
    do {
      _ = try await provider.generate(
        .init(provider: "openai", model: "gpt-5-mini", messages: [.init(role: "user", text: "入力")])
      ) { _ in }
      XCTFail("未完了を拒否すること")
    } catch { XCTAssertEqual((error as? GatewayError)?.kind, "incomplete") }
  }
  func testSSEの複数data行とコメントを処理する() throws {
    var parser = SSERecord()
    XCTAssertNil(try parser.feed(": heartbeat"))
    XCTAssertNil(try parser.feed("event: output"))
    XCTAssertNil(try parser.feed("data: {\"delta\":"))
    XCTAssertNil(try parser.feed("data: \"日本語\"}"))
    XCTAssertEqual(try parser.feed("")?["delta"].string, "日本語")
    XCTAssertNil(try parser.feed("data: [DONE]"))
    XCTAssertNil(try parser.feed(""))
  }
  func testSSEの分割UTF8と空行とCRLFを保持する() throws {
    let bytes = Data("data: {\"text\":\"日本語\"}\r\n\r\n: comment\n\ndata: {\"text\":\"次\"}\n\n".utf8)
    var decoder = SSEBytes()
    var values: [JSONValue] = []
    for byte in bytes { if let value = try decoder.feed(byte) { values.append(value) } }
    XCTAssertEqual(values.map { $0["text"].string }, ["日本語", "次"])
  }

  func testキー変更前の生成を成功として確定しない() async throws {
    let settings = try GatewaySettingsStore(
      url: URL(fileURLWithPath: "/private/tmp/ag-unused-\(UUID().uuidString).json"))
    let http = FixtureHTTP(kind: .openai, hold: true)
    let provider = APIProvider(
      kind: .openai, storage: MemoryCredentials(), http: http, settings: settings)
    let generation = Task {
      try await provider.generate(
        .init(provider: "openai", model: "gpt-5-mini", messages: [.init(role: "user", text: "入力")])
      ) { _ in }
    }
    for _ in 0..<1000 {
      if await http.paused != nil { break }
      await Task.yield()
    }
    try await provider.saveKey("replacement-secret")
    await http.resumeEvents()
    do {
      _ = try await generation.value
      XCTFail("古い認証の結果を拒否すること")
    } catch { XCTAssertEqual((error as? GatewayError)?.kind, "credentials_changed") }
    let summary = try await provider.summary()
    XCTAssertFalse(summary.connected)
    XCTAssertTrue(summary.models.isEmpty)
  }

}
