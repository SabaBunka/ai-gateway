import Foundation
import GatewayProtocol
import GatewayTransport

/// このactorは接続の所有権と短い状態更新だけを扱い、生成は独立したTaskへ渡します。
public actor GatewaySession {
  private struct Conversation {
    var history: [GatewayMessage] = []
    var context: GatewayGeneration?
    var busy = false
  }
  private let backend: any GatewayBackend
  private let send: @Sendable (RPCMessage) async throws -> Void
  private var initialized = false
  private var closed = false
  private var operations: [String: Task<Void, Never>] = [:]
  private var conversations: [String: Conversation] = [:]
  private var operationConversations: [String: String] = [:]

  public init(
    backend: any GatewayBackend, send: @escaping @Sendable (RPCMessage) async throws -> Void
  ) {
    self.backend = backend
    self.send = send
  }

  public func receive(_ data: Data) async {
    guard !closed else { return }
    guard let message = try? JSONDecoder().decode(RPCMessage.self, from: data),
      message.jsonrpc == "2.0", let id = message.id, !id.isEmpty, id.utf8.count <= 128,
      let method = message.method, message.result == nil, message.error == nil
    else {
      try? await send(RPCMessage(error: RPCError(.invalidParams, code: -32600)))
      return
    }
    guard operations[id] == nil else {
      // 重複IDへ2つの応答を返すと所有権が曖昧になるため、接続を失効させます。
      await close()
      return
    }
    let params = message.params ?? .object([:])
    do {
      switch method {
      case "initialize":
        guard !initialized, params["protocolVersion"].int == GatewayConstants.version,
          let name = params["clientName"].string, !name.isEmpty, name.utf8.count <= 128
        else {
          throw GatewayError("version_mismatch", "プロトコルバージョンまたは初期化要求が不正です。")
        }
        initialized = true
        try await reply(
          id,
          .object([
            "protocolVersion": .number(Double(GatewayConstants.version)),
            "maxRequests": .number(64),
            "maxFrameBytes": .number(Double(GatewayConstants.maxFrameBytes)),
          ]))
      default:
        guard initialized else { throw GatewayError("not_initialized", "最初にinitializeを送信してください。") }
        switch method {
        case "cancel":
          guard let target = params["requestID"].string else { throw GatewayError.invalidParams }
          let found = operations[target] != nil
          operations[target]?.cancel()
          try await reply(id, .object(["accepted": .bool(found)]))
        case "conversations.create":
          guard conversations.count < GatewayConstants.maxConversations else {
            throw GatewayError("overloaded", "会話数の上限に達しました。")
          }
          let conversationID = UUID().uuidString
          conversations[conversationID] = Conversation()
          try await reply(id, .object(["conversationID": .string(conversationID)]))
        case "conversations.delete":
          guard let target = params["conversationID"].string, conversations[target] != nil else {
            throw GatewayError("conversation_not_found", "会話が見つかりません。")
          }
          guard operations.count < GatewayConstants.maxRequests else {
            throw GatewayError("overloaded", "同時要求数の上限に達しました。")
          }
          conversations[target] = nil
          let targets = operationConversations.filter { $0.value == target }.keys.compactMap {
            operations[$0]
          }
          for task in targets { task.cancel() }
          // 後処理の完了待ちも独立Taskへ渡し、別要求の受信を止めません。
          operations[id] = Task {
            for task in targets { await task.value }
            await backend.releaseConversation(target)
            if !closed { try? await reply(id, .object([:])) }
            operations[id] = nil
          }
        case "providers.list", "generate":
          guard operations.count < GatewayConstants.maxRequests else {
            throw GatewayError("overloaded", "同時要求数の上限に達しました。")
          }
          let request: GatewayGeneration?
          if method == "generate" {
            guard let decoded: GatewayGeneration = try? params.decode() else {
              throw GatewayError.invalidParams
            }
            request = decoded
          } else {
            request = nil
          }
          if let request { try reserve(request) }
          operationConversations[id] = request?.conversationID
          operations[id] = Task { await perform(id, request: request) }
        default: throw GatewayError("method_not_found", "この操作は利用できません。")
        }
      }
    } catch {
      let failure = GatewayError.sanitized(error)
      try? await send(
        RPCMessage(
          id: id,
          error: RPCError(
            failure,
            code: failure.kind == "method_not_found" ? -32601 : -32000)))
    }
  }

  private func reserve(_ request: GatewayGeneration) throws {
    guard !request.provider.isEmpty, !request.messages.isEmpty, request.messages.count <= 1000,
      request.messages.allSatisfy({ ["user", "assistant"].contains($0.role) }),
      request.messages.last?.role == "user", (1...600).contains(request.timeoutSeconds),
      (1...10000).contains(request.maxTurns),
      request.maxOutputTokens.map({ (1...1_000_000).contains($0) }) ?? true
    else {
      throw GatewayError.invalidParams
    }
    if let id = request.conversationID {
      guard var value = conversations[id] else {
        throw GatewayError("conversation_not_found", "会話が見つかりません。")
      }
      guard !value.busy else { throw GatewayError("conversation_busy", "この会話は実行中です。") }
      if let old = value.context,
        old.provider != request.provider || old.model != request.model
          || old.reasoningEffort != request.reasoningEffort
          || old.instructions != request.instructions
          || old.webSearch != request.webSearch
          || value.history.count / 2 >= request.maxTurns
      {
        value.history = []
      }
      value.context = request
      value.busy = true
      conversations[id] = value
    }
  }

  private func perform(_ id: String, request: GatewayGeneration?) async {
    defer {
      operations[id] = nil
      operationConversations[id] = nil
    }
    do {
      let result: JSONValue
      if let request {
        var actual = request
        if let conversationID = request.conversationID {
          actual.messages = (conversations[conversationID]?.history ?? []) + request.messages
        }
        let emitter = GenerationEmitter(id: id, enabled: request.stream, send: send)
        try await emitter.emit(type: "started")
        let backend = self.backend
        let completion = try await withThrowingTaskGroup(of: GatewayCompletion.self) { group in
          group.addTask {
            try await backend.generate(actual) { update in
              switch update {
              case .textDelta(let text): try await emitter.emit(type: "text.delta", text: text)
              case .searchStarted: try await emitter.emit(type: "web_search.started")
              case .searchCompleted: try await emitter.emit(type: "web_search.completed")
              }
            }
          }
          group.addTask {
            try await Task.sleep(for: .seconds(request.timeoutSeconds))
            throw GatewayError.timeout
          }
          defer { group.cancelAll() }
          return try await group.next()!
        }
        try Task.checkCancellation()
        if let usage = completion.usage { try await emitter.emit(type: "usage", usage: usage) }
        if let conversationID = request.conversationID, var value = conversations[conversationID] {
          value.history = actual.messages + [.init(role: "assistant", text: completion.text)]
          let bytes = value.history.reduce(0) { $0 + $1.text.utf8.count }
          if bytes > GatewayConstants.maxFrameBytes / 2 { value.history = [] }
          value.busy = false
          conversations[conversationID] = value
        }
        result = try .encode(completion)
      } else {
        result = try .encode(await backend.providers())
      }
      try Task.checkCancellation()
      if !closed { try await reply(id, result) }
    } catch {
      if let conversationID = request?.conversationID, var value = conversations[conversationID] {
        value.history = []
        value.busy = false
        conversations[conversationID] = value
      }
      if !closed {
        try? await send(RPCMessage(id: id, error: RPCError(.sanitized(error))))
      }
    }
  }

  private func reply(_ id: String, _ result: JSONValue) async throws {
    try await send(RPCMessage(id: id, result: result))
  }

  public func close() async {
    closed = true
    for operation in operations.values { operation.cancel() }
    let ids = Array(conversations.keys)
    conversations.removeAll()
    for id in ids { await backend.releaseConversation(id) }
  }

  public var isClosed: Bool { closed }
}

private actor GenerationEmitter {
  let id: String
  let enabled: Bool
  let send: @Sendable (RPCMessage) async throws -> Void
  var sequence = 0
  init(id: String, enabled: Bool, send: @escaping @Sendable (RPCMessage) async throws -> Void) {
    self.id = id
    self.enabled = enabled
    self.send = send
  }
  func emit(type: String, text: String? = nil, usage: GatewayUsage? = nil) async throws {
    try Task.checkCancellation()
    guard enabled else { return }
    sequence += 1
    try await send(
      RPCMessage(
        method: "generation.event",
        params: .encode(
          GatewayEvent(requestID: id, sequence: sequence, type: type, text: text, usage: usage))))
  }
}
