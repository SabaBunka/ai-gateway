import Foundation
import GatewayProtocol
import GatewayTransport

public protocol CodexRPC: Sendable {
  func request(_ method: String, params: JSONValue) async throws -> JSONValue
  func subscribe(_ key: String) async -> AsyncThrowingStream<JSONValue, Error>
  func unsubscribe(_ key: String) async
}

public actor CodexRPCClient: CodexRPC {
  private struct Pending {
    let continuation: CheckedContinuation<JSONValue, Error>
    let timeout: Task<Void, Never>
  }
  private let home: URL
  private let work: URL
  private let writer = DispatchQueue(label: "com.ai-gateway.codex.stdin")
  private var process: Process?
  private var input: FileHandle?
  private var output: FileHandle?
  private var buffer = Data()
  private var nextID = 0
  private var generation = UUID()
  private var ready: Task<Void, Error>?
  private var pending: [Int: Pending] = [:]
  private var subscriptions: [String: AsyncThrowingStream<JSONValue, Error>.Continuation] = [:]
  private var path = ""
  private var reader: Task<Void, Never>?

  public init(home: URL = GatewayPaths.support.appendingPathComponent("Codex", isDirectory: true)) {
    self.home = home
    self.work = home.appendingPathComponent("work", isDirectory: true)
  }

  public static func executable(path: String) -> URL? {
    let automaticCandidates =
      [
        "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
        "/Applications/Codex.app/Contents/Resources/codex",
      ]
      + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map {
        "\($0)/codex"
      }
    return executable(path: path, automaticCandidates: automaticCandidates)
  }

  static func executable(path: String, automaticCandidates: [String]) -> URL? {
    let candidates = path.nilIfEmpty.map { [$0] } ?? automaticCandidates
    return candidates.first {
      $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0)
    }
    .map { URL(fileURLWithPath: $0) }
  }

  public func configure(path: String) {
    guard self.path != path else { return }
    stop()
    self.path = path
  }

  private func start() async throws {
    if let ready { return try await ready.value }
    guard let executable = Self.executable(path: path) else {
      throw GatewayError("codex_unavailable", "Codex CLIが見つかりません。Gatewayで実行ファイルを指定してください。")
    }
    let task = Task {
      try launch(executable)
      _ = try await raw(
        "initialize",
        params: .object([
          "clientInfo": .object([
            "name": "ai_gateway", "title": "AI Gateway", "version": "0.1.0",
          ])
        ]))
      try await write(.object(["method": "initialized"]))
    }
    ready = task
    do { try await task.value } catch {
      stop()
      throw error
    }
  }

  private func launch(_ executable: URL) throws {
    for directory in [home, work] {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try GatewayPaths.validateDirectory(directory.path, create: false)
    }
    let process = Process()
    process.executableURL = executable
    process.arguments = [
      "app-server", "--listen", "stdio://",
      "-c", "cli_auth_credentials_store=\"keyring\"", "-c", "forced_login_method=\"chatgpt\"",
      // 起動時は無効とし、生成ごとのthread/startのconfigで検索を許可します。
      "-c", "project_doc_max_bytes=0", "-c", "web_search=\"disabled\"",
      "-c", "features.shell_tool=false", "-c", "features.unified_exec=false",
      "-c", "features.apply_patch_freeform=false", "-c", "features.apps=false",
      "-c", "features.memories=false", "-c", "features.multi_agent=false",
    ]
    let inherited = ProcessInfo.processInfo.environment
    var environment: [String: String] = [:]
    for key in ["HOME", "PATH", "TMPDIR", "LANG", "LC_ALL"] { environment[key] = inherited[key] }
    environment["CODEX_HOME"] = home.path
    process.environment = environment
    process.currentDirectoryURL = work
    let stdin = Pipe()
    let stdout = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    input = stdin.fileHandleForWriting
    output = stdout.fileHandleForReading
    let token = generation
    var continuation: AsyncThrowingStream<Data, Error>.Continuation!
    let frames = AsyncThrowingStream<Data, Error>(bufferingPolicy: .bufferingOldest(64)) {
      continuation = $0
    }
    let sink = continuation!
    stdout.fileHandleForReading.readabilityHandler = { handle in
      let data = handle.availableData
      if data.isEmpty {
        sink.finish()
      } else if case .dropped = sink.yield(data) {
        sink.finish(throwing: GatewayError.disconnected)
      }
    }
    reader = Task { [weak self] in
      do { for try await data in frames { await self?.receive(data, generation: token) } } catch {}
      await self?.terminated(token)
    }
    process.terminationHandler = { [weak self] _ in Task { await self?.terminated(token) } }
    self.process = process
    try process.run()
  }

  public func request(_ method: String, params: JSONValue = .object([:])) async throws -> JSONValue
  {
    try await start()
    // 応答は要求IDで配送し、別threadの生成待ちと共有しません。
    return try await raw(method, params: params)
  }

  private func raw(_ method: String, params: JSONValue) async throws -> JSONValue {
    nextID += 1
    let id = nextID
    return try await withCheckedThrowingContinuation { continuation in
      let timeout = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
        await self?.fail(id, error: .timeout)
      }
      pending[id] = Pending(continuation: continuation, timeout: timeout)
      Task {
        do {
          try await write(
            .object(["id": .number(Double(id)), "method": .string(method), "params": params]))
        } catch { fail(id, error: GatewayError.sanitized(error)) }
      }
    }
  }

  private func write(_ message: JSONValue) async throws {
    guard let input, process?.isRunning == true else { throw GatewayError.disconnected }
    var data = try JSONEncoder().encode(message)
    guard data.count <= GatewayConstants.maxFrameBytes else { throw GatewayError.invalidParams }
    data.append(10)
    let bytes = data
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      writer.async {
        do {
          try input.write(contentsOf: bytes)
          continuation.resume()
        } catch { continuation.resume(throwing: GatewayError.disconnected) }
      }
    }
  }

  public func subscribe(_ key: String) -> AsyncThrowingStream<JSONValue, Error> {
    let stream = AsyncThrowingStream<JSONValue, Error>(bufferingPolicy: .bufferingOldest(256)) {
      continuation in
      subscriptions[key]?.finish()
      subscriptions[key] = continuation
    }
    return stream
  }
  public func unsubscribe(_ key: String) { subscriptions.removeValue(forKey: key)?.finish() }

  private func receive(_ data: Data, generation token: UUID) {
    guard token == generation else { return }
    if data.isEmpty {
      stop()
      return
    }
    buffer.append(data)
    guard buffer.count <= GatewayConstants.maxFrameBytes else {
      stop()
      return
    }
    while let newline = buffer.firstIndex(of: 10) {
      let line = buffer.prefix(upTo: newline)
      buffer.removeSubrange(...newline)
      guard let value = try? JSONDecoder().decode(JSONValue.self, from: line) else {
        stop()
        return
      }
      if let method = value["method"].string {
        if value["id"] != .null {
          // 承認・ツール要求を公開APIや設定UIへ転送せず拒否します。
          Task {
            try? await write(
              .object([
                "id": value["id"],
                "error": .object([
                  "code": .number(-32601), "message": "AI Gatewayではこの操作を利用できません。",
                ]),
              ]))
          }
        } else {
          let params = value["params"]
          let key =
            method == "account/login/completed" ? "login" : params["threadId"].string ?? "account"
          if let target = subscriptions[key], case .dropped = target.yield(value) {
            target.finish(throwing: GatewayError("overloaded", "Codexの通知バッファが上限に達しました。"))
            subscriptions[key] = nil
          }
        }
      } else if let id = value["id"].int, let operation = pending.removeValue(forKey: id) {
        operation.timeout.cancel()
        if value["error"] != .null {
          operation.continuation.resume(
            throwing: GatewayError("codex_error", "Codexが要求を処理できませんでした。認証・モデル・CLIのバージョンを確認してください。"))
        } else {
          operation.continuation.resume(returning: value["result"])
        }
      }
    }
  }

  private func fail(_ id: Int, error: GatewayError) {
    guard let operation = pending.removeValue(forKey: id) else { return }
    operation.timeout.cancel()
    operation.continuation.resume(throwing: error)
  }
  private func terminated(_ token: UUID) { if generation == token { stop() } }
  public func stop() {
    generation = UUID()
    ready = nil
    reader?.cancel()
    reader = nil
    output?.readabilityHandler = nil
    try? input?.close()
    try? output?.close()
    input = nil
    output = nil
    if let process, process.isRunning {
      process.terminate()
      Task {
        try? await Task.sleep(for: .seconds(2))
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      }
    }
    process = nil
    buffer = Data()
    for key in Array(pending.keys) { fail(key, error: .disconnected) }
    for subscription in subscriptions.values {
      subscription.finish(throwing: GatewayError.disconnected)
    }
    subscriptions.removeAll()
  }
}
