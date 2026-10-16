import Foundation
import GatewayConfiguration
import GatewayProtocol
import XCTest

@testable import GatewayCore

private actor FixtureCodex: CodexRPC {
  var subscriptions: [String: AsyncThrowingStream<JSONValue, Error>.Continuation] = [:]
  var turns: [String: Task<Void, Never>] = [:]
  var threadStarts = 0
  var threadConfigurations: [JSONValue] = []
  var searchThreads = Set<String>()
  var interruptions: [String] = []
  func subscribe(_ key: String) -> AsyncThrowingStream<JSONValue, Error> {
    AsyncThrowingStream { subscriptions[key] = $0 }
  }
  func unsubscribe(_ key: String) { subscriptions.removeValue(forKey: key)?.finish() }
  func request(_ method: String, params: JSONValue) async throws -> JSONValue {
    switch method {
    case "account/read":
      return .object([
        "account": .object(["type": "chatgpt", "email": "test@example.invalid", "planType": "plus"])
      ])
    case "model/list":
      return .object(["data": .array([.object(["model": "test-model", "isDefault": .bool(true)])])])
    case "thread/start":
      threadStarts += 1
      threadConfigurations.append(params["config"])
      if params["config"]["web_search"].string == "live" {
        searchThreads.insert("thread-\(threadStarts)")
      }
      return .object(["thread": .object(["id": .string("thread-\(threadStarts)")])])
    case "turn/start":
      let thread = params["threadId"].string!
      let turn = UUID().uuidString
      let text = params["input"].array!.first!["text"].string!
      turns[thread] = Task {
        do {
          if searchThreads.contains(thread) {
            let item: JSONValue = .object([
              "id": "search", "type": "webSearch", "query": "検索語",
              "results": .array([.object(["url": "https://example.com", "title": "公式資料"])]),
            ])
            emit("item/started", thread: thread, turn: turn, extra: ["item": item])
            emit("item/completed", thread: thread, turn: turn, extra: ["item": item])
          }
          for character in text {
            try await Task.sleep(for: .milliseconds(15))
            emit(
              "item/agentMessage/delta", thread: thread, turn: turn,
              extra: ["itemId": "message", "delta": .string(String(character))])
          }
          emit(
            "thread/tokenUsage/updated", thread: thread, turn: turn,
            extra: [
              "tokenUsage": .object([
                "last": .object([
                  "inputTokens": .number(3), "outputTokens": .number(2), "totalTokens": .number(5),
                ])
              ])
            ])
          emit(
            "turn/completed", thread: thread, turn: turn,
            extra: [
              "turn": .object(["id": .string(turn), "status": "completed", "items": .array([])])
            ])
        } catch {}
      }
      return .object(["turn": .object(["id": .string(turn)])])
    case "turn/interrupt":
      let thread = params["threadId"].string!
      interruptions.append(thread)
      turns[thread]?.cancel()
      return .object([:])
    default: return .object([:])
    }
  }
  private func emit(_ method: String, thread: String, turn: String, extra: [String: JSONValue]) {
    let params = extra.merging(["threadId": .string(thread), "turnId": .string(turn)]) { old, _ in
      old
    }
    subscriptions[thread]?.yield(.object(["method": .string(method), "params": .object(params)]))
  }
}

final class CodexTests: XCTestCase {
  private func fixture() throws -> (CodexProvider, FixtureCodex) {
    let settings = try GatewaySettingsStore(
      url: URL(fileURLWithPath: "/private/tmp/ag-settings-\(UUID().uuidString).json"))
    let rpc = FixtureCodex()
    return (CodexProvider(rpc: rpc, settings: settings), rpc)
  }
  func testOAuthの公開解除を一覧と生成に即時反映する() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = try GatewaySettingsStore(url: directory.appendingPathComponent("settings.json"))
    let rpc = FixtureCodex()
    let provider = CodexProvider(rpc: rpc, settings: settings)
    try await provider.refresh()
    let initial = await provider.summary()
    XCTAssertEqual(initial.models.map(\.id), ["test-model"])
    var configuration = GatewaySettings()
    var preference = ProviderPreferences()
    preference.modelVisibility = ["test-model": false]
    configuration.providers["oauth"] = preference
    try await settings.save(configuration)
    let filtered = await provider.summary()
    let management = await provider.summary(includeAllModels: true)
    XCTAssertTrue(filtered.models.isEmpty)
    XCTAssertNil(filtered.defaultModel)
    XCTAssertEqual(management.models, initial.models)
    for model in [nil, "test-model", "unknown-model"] as [String?] {
      do {
        _ = try await provider.generate(
          .init(
            provider: "oauth", model: model,
            messages: [.init(role: "user", text: "入力")])
        ) { _ in }
        XCTFail("非公開モデルと全解除時の生成を拒否すること")
      } catch { XCTAssertEqual((error as? GatewayError)?.kind, "model_unavailable") }
    }
    let starts = await rpc.threadStarts
    XCTAssertEqual(starts, 0)
  }

  func testCodexの並行会話と個別interruptを分離する() async throws {
    let (provider, rpc) = try fixture()
    try await provider.refresh()
    let long = Task {
      try await provider.generate(
        .init(
          provider: "oauth",
          messages: [.init(role: "user", text: String(repeating: "長", count: 100))])
      ) { _ in }
    }
    try await Task.sleep(for: .milliseconds(25))
    async let short = provider.generate(
      .init(provider: "oauth", messages: [.init(role: "user", text: "短い")])
    ) { _ in }
    long.cancel()
    do {
      _ = try await long.value
      XCTFail("キャンセルされること")
    } catch {}
    let result = try await short
    XCTAssertEqual(result.text, "短い")
    XCTAssertEqual(result.usage?.total, 5)
    let interrupted = await rpc.interruptions
    XCTAssertEqual(interrupted, ["thread-1"])
  }
  func test会話IDごとにnativeThreadを再利用する() async throws {
    let (provider, rpc) = try fixture()
    _ = try await provider.generate(
      .init(provider: "oauth", messages: [.init(role: "user", text: "一")], conversationID: "one")
    ) { _ in }
    _ = try await provider.generate(
      .init(
        provider: "oauth",
        messages: [
          .init(role: "user", text: "一"), .init(role: "assistant", text: "一"),
          .init(role: "user", text: "二"),
        ], conversationID: "one")
    ) { _ in }
    _ = try await provider.generate(
      .init(provider: "oauth", messages: [.init(role: "user", text: "別")], conversationID: "two")
    ) { _ in }
    let starts = await rpc.threadStarts
    XCTAssertEqual(starts, 2)
  }
  func test検索の切り替えでthreadを作り直し状況と出典を返す() async throws {
    let (provider, rpc) = try fixture()
    let log = GenerationUpdateLog()
    var request = GatewayGeneration(
      provider: "oauth", messages: [.init(role: "user", text: "一")], conversationID: "one",
      webSearch: true)
    let first = try await provider.generate(request) { await log.append($0) }
    XCTAssertEqual(first.webSearch?.sources, [.init(url: "https://example.com", title: "公式資料")])
    request.messages += [
      .init(role: "assistant", text: first.text), .init(role: "user", text: "二"),
    ]
    request.webSearch = false
    let second = try await provider.generate(request) { _ in }
    XCTAssertNil(second.webSearch)
    let starts = await rpc.threadStarts
    let configs = await rpc.threadConfigurations
    let updates = await log.values
    XCTAssertEqual(starts, 2)
    XCTAssertEqual(configs.map { $0["web_search"].string }, ["live", "disabled"])
    XCTAssertEqual(Array(updates.prefix(2)), [.searchStarted, .searchCompleted])
  }

  func testCodexの未対応出力上限を明示的に拒否する() async throws {
    let (provider, _) = try fixture()
    do {
      _ = try await provider.generate(
        .init(provider: "oauth", messages: [.init(role: "user", text: "入力")], maxOutputTokens: 50)
      ) { _ in }
      XCTFail("未対応設定を拒否すること")
    } catch { XCTAssertEqual((error as? GatewayError)?.kind, "unsupported_option") }
  }
  func test実Codexの初期化と独立thread作成() async throws {
    guard ProcessInfo.processInfo.environment["AI_GATEWAY_TEST_CODEX"] == "1" else {
      throw XCTSkip("実CLIの確認は明示指定時だけ実行します。")
    }
    let home = URL(fileURLWithPath: "/private/tmp/ag-codex-test-\(UUID().uuidString)")
    let rpc = CodexRPCClient(home: home)
    addTeardownBlock {
      await rpc.stop()
      try? FileManager.default.removeItem(at: home)
    }
    let account = try await rpc.request(
      "account/read", params: .object(["refreshToken": .bool(false)]))
    XCTAssertEqual(account["account"], .null)
    let params = JSONValue.object([
      "ephemeral": .bool(true), "approvalPolicy": "never", "sandbox": "read-only",
      "baseInstructions": "短く応答する",
      "config": .object(["web_search": "live"]),
    ])
    async let first = rpc.request("thread/start", params: params)
    async let second = rpc.request("thread/start", params: params)
    let values = try await [first, second]
    XCTAssertNotNil(values[0]["thread"]["id"].string)
    XCTAssertNotEqual(values[0]["thread"]["id"], values[1]["thread"]["id"])
  }
}
