import Foundation
import GatewayProtocol
import GatewayTransport

public protocol GatewayAccess: Sendable {
  func providers() async throws -> [GatewayProvider]
  func generate(_ request: GatewayGeneration, onEvent: @escaping @Sendable (GatewayEvent) -> Void)
    async throws -> GatewayCompletion
  func createConversation() async throws -> String
  func deleteConversation(_ id: String) async throws
}

public actor GatewayClient: GatewayAccess {
  private struct Pending {
    let continuation: CheckedContinuation<JSONValue, Error>
    let event: @Sendable (GatewayEvent) -> Void
    let deadline: Task<Void, Never>
  }
  private let path: String
  private let name: String
  private var connection: LineConnection?
  private var transport: LineConnection?
  private var connecting: Task<LineConnection, Error>?
  private var reader: Task<Void, Never>?
  private var pending: [String: Pending] = [:]
  private var epoch = UUID()

  public init(socketPath: String = GatewayPaths.socket, clientName: String) {
    self.path = socketPath
    self.name = clientName
  }

  public func providers() async throws -> [GatewayProvider] {
    try await request("providers.list").decode()
  }

  public func createConversation() async throws -> String {
    let result = try await request("conversations.create")
    guard let id = result["conversationID"].string else { throw GatewayError.disconnected }
    return id
  }

  public func deleteConversation(_ id: String) async throws {
    _ = try await request("conversations.delete", params: .object(["conversationID": .string(id)]))
  }

  public func generate(
    _ request: GatewayGeneration,
    onEvent: @escaping @Sendable (GatewayEvent) -> Void = { _ in }
  ) async throws -> GatewayCompletion {
    try await self.request(
      "generate", params: .encode(request), timeout: request.timeoutSeconds + 5, event: onEvent
    ).decode()
  }

  public func disconnect() async {
    epoch = UUID()
    connecting?.cancel()
    connecting = nil
    let previous = transport
    transport = nil
    connection = nil
    reader?.cancel()
    reader = nil
    failPending()
    await previous?.close()
  }

  private func connected() async throws -> LineConnection {
    if let connection { return connection }
    if let connecting { return try await connecting.value }
    let token = epoch
    let task = Task<LineConnection, Error> {
      let connection = try await LineConnection.connect(path: path, group: GatewayEventLoops.shared)
      guard token == epoch, !Task.isCancelled else {
        await connection.close()
        throw GatewayError.disconnected
      }
      install(connection)
      do {
        let result = try await exchange(
          "initialize",
          params: .object([
            "protocolVersion": .number(Double(GatewayConstants.version)),
            "clientName": .string(name),
          ]), connection: connection)
        guard result["protocolVersion"].int == GatewayConstants.version else {
          throw GatewayError.disconnected
        }
        return connection
      } catch {
        await ended(connection)
        throw error
      }
    }
    connecting = task
    do {
      let result = try await task.value
      guard token == epoch, transport === result else { throw GatewayError.disconnected }
      connection = result
      connecting = nil
      return result
    } catch {
      if token == epoch { connecting = nil }
      throw GatewayError.sanitized(error)
    }
  }

  private func install(_ connection: LineConnection) {
    transport = connection
    reader = Task { [weak self] in
      do {
        for try await frame in connection.frames {
          try Task.checkCancellation()
          guard let self else { break }
          await self.receive(frame, from: connection)
        }
      } catch {}
      await self?.ended(connection)
    }
  }

  private func ended(_ previous: LineConnection) async {
    guard transport === previous else { return }
    transport = nil
    connection = nil
    failPending()
    await previous.close()
  }

  private func failPending() {
    let operations = pending.values
    pending.removeAll()
    for value in operations {
      value.deadline.cancel()
      value.continuation.resume(throwing: GatewayError.disconnected)
    }
  }

  private func receive(_ data: Data, from source: LineConnection) {
    guard transport === source else { return }
    guard let message = try? JSONDecoder().decode(RPCMessage.self, from: data),
      message.jsonrpc == "2.0"
    else {
      Task { await disconnect() }
      return
    }
    if message.method == "generation.event",
      let event = try? message.params?.decode(GatewayEvent.self)
    {
      pending[event.requestID]?.event(event)
    } else if let id = message.id, let value = pending.removeValue(forKey: id) {
      value.deadline.cancel()
      if let error = message.error {
        value.continuation.resume(throwing: error.data)
      } else if let result = message.result {
        value.continuation.resume(returning: result)
      } else {
        value.continuation.resume(throwing: GatewayError.disconnected)
      }
    }
  }

  private func request(
    _ method: String, params: JSONValue = .object([:]), timeout: Int = 35,
    event: @escaping @Sendable (GatewayEvent) -> Void = { _ in }
  ) async throws -> JSONValue {
    let connection = try await connected()
    try Task.checkCancellation()
    return try await exchange(
      method, params: params, connection: connection, timeout: timeout, event: event)
  }

  private func exchange(
    _ method: String, params: JSONValue, connection: LineConnection,
    timeout: Int = 35, event: @escaping @Sendable (GatewayEvent) -> Void = { _ in }
  ) async throws -> JSONValue {
    let id = UUID().uuidString
    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { continuation in
        let deadline = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(max(1, timeout))) } catch { return }
          await self?.cancel(id, reason: .timeout)
        }
        pending[id] = Pending(continuation: continuation, event: event, deadline: deadline)
        Task {
          do { try await connection.send(RPCMessage(id: id, method: method, params: params)) } catch
          { fail(id, error: GatewayError.sanitized(error)) }
        }
      }
    } onCancel: {
      Task { await self.cancel(id, reason: .cancelled) }
    }
  }

  private func fail(_ id: String, error: GatewayError) {
    guard let value = pending.removeValue(forKey: id) else { return }
    value.deadline.cancel()
    value.continuation.resume(throwing: error)
  }

  private func cancel(_ id: String, reason: GatewayError) async {
    guard pending[id] != nil else { return }
    fail(id, error: reason)
    if let connection {
      try? await connection.send(
        RPCMessage(
          id: UUID().uuidString, method: "cancel",
          params: .object(["requestID": .string(id)])))
    }
  }
}
