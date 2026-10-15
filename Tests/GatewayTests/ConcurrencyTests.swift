import Foundation
import GatewayClient
import GatewayCore
import GatewayProtocol
import GatewayTransport
import XCTest

private final class EventLog: @unchecked Sendable {
  private let lock = NSLock()
  private var events: [GatewayEvent] = []
  func append(_ event: GatewayEvent) { lock.withLock { events.append(event) } }
  var values: [GatewayEvent] { lock.withLock { events } }
}

private actor TestBackend: GatewayBackend {
  var active = 0
  var maximumActive = 0
  var histories: [[GatewayMessage]] = []
  func providers() async throws -> [GatewayProvider] {
    [.init(id: "test", name: "テスト", configured: true)]
  }
  func generate(_ request: GatewayGeneration, update: @escaping GenerationUpdateHandler)
    async throws
    -> GatewayCompletion
  {
    active += 1
    maximumActive = max(maximumActive, active)
    histories.append(request.messages)
    defer { active -= 1 }
    if request.webSearch {
      try await update(.searchStarted)
      try await update(.searchCompleted)
    }
    let text = request.messages.last!.text
    for character in text {
      try await Task.sleep(for: .milliseconds(30))
      try await update(.textDelta(String(character)))
    }
    return .init(
      text: text, provider: "test", authentication: "テスト", model: "test",
      webSearch: request.webSearch
        ? .init(sources: [.init(url: "https://example.com", title: "公式資料")]) : nil)
  }
}

final class ConcurrencyTests: XCTestCase {
  private func start() async throws -> (
    TestBackend, GatewayClient, GatewayClient, Task<Void, Error>, String
  ) {
    let directory = "/private/tmp/ag-test-\(UUID().uuidString)"
    let path = directory + "/gateway.sock"
    let backend = TestBackend()
    let server = GatewayServer(backend: backend)
    let task = Task { try await server.run(socketPath: path) }
    for _ in 0..<100 {
      if (try? GatewayPaths.validateSocket(path)) != nil { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let one = GatewayClient(socketPath: path, clientName: "one")
    let two = GatewayClient(socketPath: path, clientName: "two")
    _ = try await one.providers()
    addTeardownBlock {
      await one.disconnect()
      await two.disconnect()
      task.cancel()
      _ = try? await task.value
      try? FileManager.default.removeItem(atPath: directory)
    }
    return (backend, one, two, task, path)
  }

  func test同一接続と複数クライアントの要求が同時成功する() async throws {
    let (backend, one, two, _, _) = try await start()
    let request = GatewayGeneration(provider: "test", messages: [.init(role: "user", text: "並行処理")])
    async let a = one.generate(request)
    async let b = one.generate(request)
    async let c = two.generate(request)
    let results = try await [a, b, c]
    XCTAssertEqual(results.map(\.text), ["並行処理", "並行処理", "並行処理"])
    let maximum = await backend.maximumActive
    XCTAssertEqual(maximum, 3)
  }

  func test個別cancelで別要求を中断しない() async throws {
    let (_, one, _, _, _) = try await start()
    let long = Task {
      try await one.generate(
        .init(
          provider: "test",
          messages: [.init(role: "user", text: String(repeating: "長", count: 100))]))
    }
    try await Task.sleep(for: .milliseconds(50))
    async let short = one.generate(
      .init(provider: "test", messages: [.init(role: "user", text: "短")]))
    long.cancel()
    do {
      _ = try await long.value
      XCTFail("キャンセルされること")
    } catch { XCTAssertEqual((error as? GatewayError)?.kind, "cancelled") }
    let result = try await short
    XCTAssertEqual(result.text, "短")
  }

  func test同一会話の重複だけを拒否し履歴を他会話へ混ぜない() async throws {
    let (backend, one, _, _, _) = try await start()
    let id = try await one.createConversation()
    let request = GatewayGeneration(
      provider: "test", messages: [.init(role: "user", text: "会話")], conversationID: id)
    let first = Task { try await one.generate(request) }
    try await Task.sleep(for: .milliseconds(15))
    do {
      _ = try await one.generate(request)
      XCTFail("重複を拒否すること")
    } catch { XCTAssertEqual((error as? GatewayError)?.kind, "conversation_busy") }
    _ = try await first.value
    _ = try await one.generate(request)
    let other = try await one.createConversation()
    _ = try await one.generate(
      .init(provider: "test", messages: [.init(role: "user", text: "別")], conversationID: other))
    let histories = await backend.histories
    XCTAssertEqual(histories.map(\.count), [1, 3, 1])
  }

  func test検索設定と出典をIPCで受け渡し設定変更時に履歴をリセットする() async throws {
    let (backend, one, _, _, _) = try await start()
    let id = try await one.createConversation()
    var request = GatewayGeneration(
      provider: "test", messages: [.init(role: "user", text: "一")], conversationID: id)
    _ = try await one.generate(request)
    request.webSearch = true
    let events = EventLog()
    let response = try await one.generate(request) { events.append($0) }
    XCTAssertEqual(
      events.values.map(\.type),
      ["started", "web_search.started", "web_search.completed", "text.delta"])
    XCTAssertEqual(events.values.map(\.sequence), [1, 2, 3, 4])
    _ = try await one.generate(request)
    XCTAssertEqual(response.webSearch?.sources.first?.url, "https://example.com")
    let histories = await backend.histories
    XCTAssertEqual(histories.map(\.count), [1, 1, 3])
  }

  func test他接続の会話を使えない() async throws {
    let (_, one, two, _, _) = try await start()
    let id = try await one.createConversation()
    do {
      _ = try await two.generate(
        .init(provider: "test", messages: [.init(role: "user", text: "入力")], conversationID: id))
      XCTFail("会話の所有者を検証すること")
    } catch { XCTAssertEqual((error as? GatewayError)?.kind, "conversation_not_found") }
  }
  func test実行中の会話削除で別要求を中断しない() async throws {
    let (_, one, _, _, _) = try await start()
    let id = try await one.createConversation()
    let long = Task {
      try await one.generate(
        .init(
          provider: "test",
          messages: [.init(role: "user", text: String(repeating: "長", count: 100))],
          conversationID: id))
    }
    try await Task.sleep(for: .milliseconds(50))
    async let short = one.generate(
      .init(provider: "test", messages: [.init(role: "user", text: "短")]))
    try await one.deleteConversation(id)
    do {
      _ = try await long.value
      XCTFail("会話の要求だけ中断すること")
    } catch { XCTAssertEqual((error as? GatewayError)?.kind, "cancelled") }
    let result = try await short
    XCTAssertEqual(result.text, "短")
    do {
      _ = try await one.generate(
        .init(provider: "test", messages: [.init(role: "user", text: "入力")], conversationID: id))
      XCTFail("削除された会話を拒否すること")
    } catch { XCTAssertEqual((error as? GatewayError)?.kind, "conversation_not_found") }
  }

  func test期限切れの後も別要求を開始できる() async throws {
    let (_, one, _, _, _) = try await start()
    do {
      _ = try await one.generate(
        .init(
          provider: "test",
          messages: [.init(role: "user", text: String(repeating: "長", count: 100))],
          timeoutSeconds: 1))
      XCTFail("期限切れになること")
    } catch { XCTAssertEqual((error as? GatewayError)?.kind, "timeout") }
    let response = try await one.generate(
      .init(provider: "test", messages: [.init(role: "user", text: "短")]))
    XCTAssertEqual(response.text, "短")
  }

  func test切断後は会話が失効し接続を張り直す() async throws {
    let (_, one, _, _, _) = try await start()
    let id = try await one.createConversation()
    await one.disconnect()
    let providers = try await one.providers()
    XCTAssertEqual(providers.first?.id, "test")
    do {
      _ = try await one.generate(
        .init(provider: "test", messages: [.init(role: "user", text: "入力")], conversationID: id))
      XCTFail("以前の会話を拒否すること")
    } catch { XCTAssertEqual((error as? GatewayError)?.kind, "conversation_not_found") }
  }

  func testRustクライアントのstream生成() async throws {
    guard let executable = ProcessInfo.processInfo.environment["AI_GATEWAY_RUST_EXAMPLE"] else {
      throw XCTSkip("Rust接続例のパスを指定した場合だけ実行します。")
    }
    let (_, _, _, _, path) = try await start()
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = ["--socket", path, "--web-search", "test", "日本語"]
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    for _ in 0..<500 {
      if !process.isRunning { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    if process.isRunning {
      process.terminate()
      XCTFail("Rust接続例が期限内に完了すること")
    }
    process.waitUntilExit()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    XCTAssertEqual(process.terminationStatus, 0)
    XCTAssertTrue(text.contains("日本語"))
    XCTAssertTrue(text.contains("https://example.com"))
  }

}
