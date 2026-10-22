import Foundation
import GatewayConfiguration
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
  let modelIDs: [String]
  let incomplete: Bool
  let hold: Bool
  var paused: CheckedContinuation<Void, Never>?
  func resumeEvents() {
    paused?.resume()
    paused = nil
  }
  init(
    kind: APIProvider.Kind, incomplete: Bool = false, hold: Bool = false,
    modelIDs: [String] = ["gpt-5-mini"]
  ) {
    self.modelIDs = modelIDs
    self.kind = kind
    self.incomplete = incomplete
    self.hold = hold
  }
  func json(_ request: URLRequest) async throws -> JSONValue {
    requests.append(request)
    return kind == .openai
      ? .object(["data": .array(modelIDs.map { .object(["id": .string($0)]) })])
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

private final class WaitingCredentials: CredentialStorage, @unchecked Sendable {
  let started = XCTestExpectation(description: "認証確認開始")
  let release = DispatchSemaphore(value: 0)
  func read(provider: String) throws -> String {
    started.fulfill()
    release.wait()
    throw GatewayError("credentials_unavailable", "認証が拒否されました。")
  }
  func save(provider: String, value: String) throws {}
}

final class ProviderTests: XCTestCase {
  func test認証待ちと拒否が状態取得を妨げず保存後に復旧する() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = try GatewaySettingsStore(url: directory.appendingPathComponent("settings.json"))
    let storage = WaitingCredentials()
    let provider = APIProvider(
      kind: .gemini, storage: storage, http: FixtureHTTP(kind: .gemini), settings: settings)
    let initial = try await provider.summary()
    XCTAssertFalse(initial.configured)
    let discovery = Task { await provider.discover() }
    await fulfillment(of: [storage.started], timeout: 2)
    // 認証操作を保留したまま一覧を取得できることを確認します。
    let summaryReady = expectation(description: "認証待ち中の一覧応答")
    let summaryTask = Task {
      let summary = try await provider.summary()
      let status = await provider.credentialStatus()
      XCTAssertFalse(summary.configured)
      XCTAssertEqual(status["state"].string, "checking")
      summaryReady.fulfill()
    }
    await fulfillment(of: [summaryReady], timeout: 2)
    storage.release.signal()
    try await summaryTask.value
    await discovery.value
    let failed = await provider.credentialStatus()
    XCTAssertEqual(failed["state"].string, "failed")
    _ = try await provider.summary()
    try await provider.saveKey("replacement")
    _ = try await provider.refresh()
    let restored = try await provider.summary()
    let status = await provider.credentialStatus()
    XCTAssertTrue(restored.configured)
    XCTAssertTrue(restored.connected)
    XCTAssertEqual(status["state"].string, "ready")
    XCTAssertNil(status["error"].string)
  }

  func test公開モデルの絞り込みを保存し一覧と生成に適用する() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("settings.json")
    let settings = try GatewaySettingsStore(url: url)
    for kind in [APIProvider.Kind.openai, .gemini] {
      let http = FixtureHTTP(kind: kind, modelIDs: ["gpt-5-mini", "gpt-5"])
      let provider = APIProvider(
        kind: kind, storage: MemoryCredentials(), http: http, settings: settings)
      _ = try await provider.refresh()
      let initial = try await provider.summary()
      XCTAssertFalse(initial.models.isEmpty, "初期状態はすべて公開すること")
      var configuration = await settings.snapshot()
      var preference = ProviderPreferences()
      preference.model = initial.models[0].id
      preference.modelVisibility = [initial.models[0].id: false]
      configuration.providers[kind.rawValue] = preference
      try await settings.save(configuration)
      let reloaded = try GatewaySettingsStore(url: url)
      let stored = await reloaded.snapshot()
      XCTAssertEqual(stored, configuration)
      _ = try await provider.refresh()
      let filtered = try await provider.summary()
      let management = try await provider.summary(includeAllModels: true)
      XCTAssertEqual(management.models, initial.models, "管理画面では解除したモデルも表示すること")
      XCTAssertFalse(filtered.models.contains { $0.id == initial.models[0].id })
      XCTAssertEqual(filtered.defaultModel, filtered.models.first?.id)
      let before = await http.requests.count
      do {
        _ = try await provider.generate(
          .init(
            provider: kind.rawValue, model: initial.models[0].id,
            messages: [.init(role: "user", text: "入力")])
        ) { _ in }
        XCTFail("公開していないモデルの直接指定を拒否すること")
      } catch { XCTAssertEqual((error as? GatewayError)?.kind, "model_unavailable") }
      if filtered.models.isEmpty {
        XCTAssertNil(filtered.defaultModel)
        do {
          _ = try await provider.generate(
            .init(
              provider: kind.rawValue,
              messages: [.init(role: "user", text: "入力")])
          ) { _ in }
          XCTFail("全解除時は既定モデルでも生成しないこと")
        } catch { XCTAssertEqual((error as? GatewayError)?.kind, "model_unavailable") }
        let after = await http.requests.count
        XCTAssertEqual(before, after)
      } else {
        let response = try await provider.generate(
          .init(
            provider: kind.rawValue,
            messages: [.init(role: "user", text: "入力")])
        ) { _ in }
        XCTAssertEqual(response.model, filtered.defaultModel)
      }
    }
  }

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
  func test検索非対応モデルと推論設定を生成HTTP送信前に拒否する() async throws {
    let settings = try GatewaySettingsStore(
      url: URL(fileURLWithPath: "/private/tmp/ag-search-options-\(UUID().uuidString).json"))
    let http = FixtureHTTP(kind: .openai, modelIDs: ["text-embedding-3-small", "gpt-5"])
    let provider = APIProvider(
      kind: .openai, storage: MemoryCredentials(), http: http, settings: settings)
    for (model, effort) in [("text-embedding-3-small", nil), ("gpt-5", "minimal")] {
      do {
        _ = try await provider.generate(
          .init(
            provider: "openai", model: model, reasoningEffort: effort,
            messages: [.init(role: "user", text: "質問")], webSearch: true)
        ) { _ in }
        XCTFail("未対応の検索設定を拒否すること")
      } catch { XCTAssertEqual((error as? GatewayError)?.kind, "unsupported_option") }
    }
    let requests = await http.requests
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(requests.first?.url?.path, "/v1/models")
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
