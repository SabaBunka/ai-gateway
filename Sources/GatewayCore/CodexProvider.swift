import Foundation
import GatewayConfiguration
import GatewayProtocol

public actor CodexProvider {
  private struct ThreadState {
    let id: String
    let model: String
    let effort: String?
    let instructions: String
    let webSearch: Bool
    var messageCount: Int
  }
  private let rpc: any CodexRPC
  private let settings: GatewaySettingsStore
  private var account: JSONValue = .null
  private var models: [GatewayModel] = []
  private var threads: [String: ThreadState] = [:]
  private var loading: Task<Void, Error>?
  private var authenticating = false
  private var loginID: String?
  private var loginEvents: AsyncThrowingStream<JSONValue, Error>?
  private var revision = 0
  public init(rpc: any CodexRPC, settings: GatewaySettingsStore) {
    self.rpc = rpc
    self.settings = settings
  }

  private func configure() async {
    if let client = rpc as? CodexRPCClient {
      await client.configure(path: settings.snapshot().codexPath)
    }
  }
  public func summary(includeAllModels: Bool = false) async -> GatewayProvider {
    let preference = await settings.snapshot().providers["oauth"] ?? ProviderPreferences()
    let selection = ProviderModelSelection(models: models, preference: preference)
    return .init(
      id: "oauth", name: "ChatGPT サブスク", configured: account != .null, connected: account != .null,
      enabled: preference.enabled, models: includeAllModels ? models : selection.models,
      defaultModel: selection.defaultModel,
      defaultReasoningEffort: preference.reasoningEffort.nilIfEmpty, supportsOutputLimit: false,
      supportsWebSearch: true)
  }
  public func readRateLimits() async throws -> JSONValue {
    let token = revision
    await configure()
    let current = try await rpc.request(
      "account/read", params: .object(["refreshToken": .bool(false)]))["account"]
    guard token == revision else { throw GatewayError.cancelled }
    account = current["type"].string == "chatgpt" ? current : .null
    guard account != .null else {
      throw GatewayError("authentication_required", "ChatGPTへ接続してください。")
    }
    let result = try await rpc.request("account/rateLimits/read", params: .object([:]))
    guard token == revision else { throw GatewayError.cancelled }
    return result
  }
  public func accountInfo() -> JSONValue { account }
  public func refresh() async throws {
    if let loading { return try await loading.value }
    let token = revision
    let task = Task {
      await configure()
      let value = try await rpc.request(
        "account/read", params: .object(["refreshToken": .bool(true)]))["account"]
      guard token == revision else { throw GatewayError.cancelled }
      account = value["type"].string == "chatgpt" ? value : .null
      if account == .null {
        models = []
        return
      }
      var result: [GatewayModel] = []
      var cursor: String?
      var seen = Set<String>()
      repeat {
        var params: [String: JSONValue] = ["limit": .number(100), "includeHidden": .bool(false)]
        if let cursor { params["cursor"] = .string(cursor) }
        let page = try await rpc.request("model/list", params: .object(params))
        guard let entries = page["data"].array else {
          throw GatewayError("codex_error", "Codexのモデル一覧が不正です。")
        }
        for entry in entries {
          guard let id = entry["model"].string, !result.contains(where: { $0.id == id }) else {
            continue
          }
          result.append(
            .init(
              id: id, name: entry["displayName"].string,
              reasoningEfforts: (entry["supportedReasoningEfforts"].array ?? []).compactMap {
                $0["reasoningEffort"].string
              },
              isDefault: entry["isDefault"].bool ?? false, supportsWebSearch: true))
        }
        cursor = page["nextCursor"].string
        if let cursor, !seen.insert(cursor).inserted {
          throw GatewayError("codex_error", "モデル一覧を完了できません。")
        }
      } while cursor != nil
      guard token == revision else { throw GatewayError.cancelled }
      models = result
    }
    loading = task
    do {
      try await task.value
      loading = nil
    } catch {
      loading = nil
      throw error
    }
  }

  public func login() async throws -> JSONValue {
    guard !authenticating, loginID == nil else {
      throw GatewayError("authentication_busy", "認証操作は既に実行中です。")
    }
    authenticating = true
    defer { authenticating = false }
    await configure()
    loginEvents = await rpc.subscribe("login")
    do {
      let value = try await rpc.request("account/login/start", params: .object(["type": "chatgpt"]))
      guard let raw = value["authUrl"].string, let url = URL(string: raw), url.scheme == "https",
        ["auth.openai.com", "chatgpt.com"].contains(url.host ?? ""), url.user == nil,
        url.password == nil,
        let id = value["loginId"].string
      else {
        throw GatewayError("codex_error", "ログイン情報が不正です。")
      }
      loginID = id
      return value
    } catch {
      loginEvents = nil
      await rpc.unsubscribe("login")
      throw error
    }
  }
  public func waitForLogin(_ loginID: String) async throws {
    guard self.loginID == loginID, let events = loginEvents else {
      throw GatewayError.invalidParams
    }
    do {
      for try await event in events {
        try Task.checkCancellation()
        guard event["params"]["loginId"].string == loginID else { continue }
        guard event["params"]["success"].bool == true else {
          throw GatewayError("authentication_required", "ChatGPTへログインできませんでした。")
        }
        await finishLogin(loginID)
        try await refresh()
        return
      }
      throw GatewayError.disconnected
    } catch {
      await cancelLogin(loginID)
      throw error
    }
  }
  private func finishLogin(_ id: String) async {
    guard loginID == id else { return }
    // unsubscribeが完了するまで新しいloginを開始させません。
    await rpc.unsubscribe("login")
    loginID = nil
    loginEvents = nil
  }
  public func cancelLogin(_ loginID: String) async {
    guard self.loginID == loginID else { return }
    _ = try? await rpc.request(
      "account/login/cancel", params: .object(["loginId": .string(loginID)]))
    await finishLogin(loginID)
  }
  public func logout() async throws {
    await configure()
    _ = try await rpc.request("account/logout", params: .object([:]))
    invalidate()
  }
  public func invalidate() {
    revision += 1
    account = .null
    models = []
    threads.removeAll()
    loading?.cancel()
    loading = nil
  }
  public func releaseConversation(_ id: String) { threads[id] = nil }

  public func generate(_ request: GatewayGeneration, update: @escaping GenerationUpdateHandler)
    async throws
    -> GatewayCompletion
  {
    guard request.maxOutputTokens == nil else {
      throw GatewayError("unsupported_option", "ChatGPTサブスクでは出力トークン上限を指定できません。")
    }
    let preference = await settings.snapshot().providers["oauth"] ?? ProviderPreferences()
    guard preference.enabled else { throw GatewayError("provider_disabled", "このProviderは無効です。") }
    if account == .null { try await refresh() }
    guard account != .null else {
      throw GatewayError("authentication_required", "GatewayでChatGPTへログインしてください。")
    }
    let model = try ProviderModelSelection(models: models, preference: preference).resolve(
      request.model)
    let effort = request.reasoningEffort?.nilIfEmpty ?? preference.reasoningEffort.nilIfEmpty
    if let effort, !effort.isEmpty,
      !(models.first { $0.id == model }?.reasoningEfforts ?? []).contains(effort)
    {
      throw GatewayError("unsupported_option", "このモデルの推論値は対応を確認できません。")
    }
    let token = revision
    let reused = request.conversationID.flatMap { threads[$0] }.flatMap { value -> ThreadState? in
      value.model == model && value.effort == effort && value.instructions == request.instructions
        && value.webSearch == request.webSearch
        && request.messages.count == value.messageCount + 1 ? value : nil
    }
    let threadID: String
    if let reused {
      threadID = reused.id
    } else {
      let thread = try await rpc.request(
        "thread/start",
        params: .object([
          "model": .string(model), "modelProvider": "openai", "ephemeral": .bool(true),
          "approvalPolicy": "never", "sandbox": "read-only",
          "baseInstructions": .string(request.instructions),
          "developerInstructions": "Web検索で確認した情報には、参照したページのURLをMarkdownのリンクとして添えてください。",
          "config": .object(["web_search": .string(request.webSearch ? "live" : "disabled")]),
        ]))
      guard let id = thread["thread"]["id"].string else {
        throw GatewayError("codex_error", "会話を開始できません。")
      }
      threadID = id
    }
    let events = await rpc.subscribe(threadID)
    let cancellation = TurnCancellation(rpc: rpc, threadID: threadID)
    do {
      let response = try await withTaskCancellationHandler {
        let input: String
        if reused != nil || request.messages.count == 1 {
          input = request.messages.last!.text
        } else {
          input =
            "以下の会話の最後のユーザー入力に応答してください。\n"
            + String(decoding: try JSONEncoder().encode(request.messages), as: UTF8.self)
        }
        var params: [String: JSONValue] = [
          "threadId": .string(threadID),
          "input": .array([
            .object(["type": "text", "text": .string(input)])
          ]),
        ]
        if let effort, !effort.isEmpty { params["effort"] = .string(effort) }
        let started = try await rpc.request("turn/start", params: .object(params))
        guard let turnID = started["turn"]["id"].string else {
          throw GatewayError("codex_error", "生成を開始できません。")
        }
        await cancellation.setTurn(turnID)
        try Task.checkCancellation()
        var texts: [String: String] = [:]
        var order: [String] = []
        var usage: GatewayUsage?
        var search = WebSearchMetadata()
        for try await event in events {
          try Task.checkCancellation()
          let params = event["params"]
          let method = event["method"].string
          if method == "thread/tokenUsage/updated", params["turnId"].string == turnID {
            usage = Self.parseUsage(params["tokenUsage"]["last"])
          } else if ["item/started", "item/completed"].contains(method ?? ""),
            params["turnId"].string == turnID, params["item"]["type"].string == "webSearch"
          {
            search.readCodex(params["item"])
            try await update(method == "item/started" ? .searchStarted : .searchCompleted)
          } else if method == "item/agentMessage/delta", params["turnId"].string == turnID,
            let item = params["itemId"].string, let text = params["delta"].string
          {
            if texts[item] == nil { order.append(item) }
            texts[item, default: ""] += text
            guard
              texts.values.reduce(0, { $0 + $1.utf8.count }) <= GatewayConstants.maxFrameBytes / 2
            else {
              throw GatewayError("response_too_large", "生成テキストの上限に達しました。")
            }
            try await update(.textDelta(text))
          } else if method == "item/completed", params["turnId"].string == turnID,
            params["item"]["type"].string == "agentMessage", let id = params["item"]["id"].string,
            let text = params["item"]["text"].string
          {
            if texts[id] == nil {
              order.append(id)
              try await update(.textDelta(text))
            }
            texts[id] = text
          } else if method == "turn/completed", params["turn"]["id"].string == turnID {
            guard params["turn"]["status"].string == "completed" else {
              throw GatewayError("incomplete", "Codexの生成が完了しませんでした。")
            }
            for item in params["turn"]["items"].array ?? [] {
              search.readCodex(item)
              guard item["type"].string == "agentMessage" else { continue }
              if let id = item["id"].string, let text = item["text"].string {
                if texts[id] == nil { order.append(id) }
                texts[id] = text
              }
            }
            let text = order.compactMap { texts[$0] }.joined(separator: "\n")
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
              throw GatewayError("incomplete", "テキスト応答がありません。")
            }
            return GatewayCompletion(
              text: text, provider: "oauth", authentication: "OpenAI OAuth", model: model,
              reasoningEffort: effort, usage: usage,
              webSearch: search.searched ? search.result : nil)
          }
        }
        throw GatewayError.disconnected
      } onCancel: {
        Task { await cancellation.cancel() }
      }
      await rpc.unsubscribe(threadID)
      try Task.checkCancellation()
      guard token == revision else {
        throw GatewayError("credentials_changed", "認証またはCLI設定が変更されました。")
      }
      if let id = request.conversationID {
        threads[id] = ThreadState(
          id: threadID, model: model, effort: effort, instructions: request.instructions,
          webSearch: request.webSearch,
          messageCount: request.messages.count + 1)
      }
      return response
    } catch {
      await cancellation.cancel()
      await rpc.unsubscribe(threadID)
      if let id = request.conversationID { threads[id] = nil }
      throw error
    }
  }
  static func parseUsage(_ value: JSONValue) -> GatewayUsage? {
    guard let input = value["inputTokens"].int, let output = value["outputTokens"].int,
      let total = value["totalTokens"].int
    else { return nil }
    return .init(
      input: input, cachedInput: value["cachedInputTokens"].int ?? 0, output: output,
      reasoningOutput: value["reasoningOutputTokens"].int ?? 0, total: total)
  }
}

private actor TurnCancellation {
  let rpc: any CodexRPC
  let threadID: String
  var turnID: String?
  var cancelled = false
  var sent = false
  init(rpc: any CodexRPC, threadID: String) {
    self.rpc = rpc
    self.threadID = threadID
  }
  func setTurn(_ value: String) async {
    turnID = value
    if cancelled { await interrupt() }
  }
  func cancel() async {
    cancelled = true
    await rpc.unsubscribe(threadID)
    await interrupt()
  }
  private func interrupt() async {
    guard let turnID, !sent else { return }
    sent = true
    _ = try? await rpc.request(
      "turn/interrupt", params: .object(["threadId": .string(threadID), "turnId": .string(turnID)]))
  }
}
