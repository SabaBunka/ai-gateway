import Foundation
import GatewayTransport

public actor GatewayServer {
  private let backend: any GatewayBackend
  private var connections: [UUID: LineConnection] = [:]
  private var stopped = false
  public init(backend: any GatewayBackend) { self.backend = backend }

  public func run(socketPath: String = GatewayPaths.socket) async throws {
    let lease = try SocketLease(path: socketPath)
    let channel = try await LineConnection.listen(path: socketPath, group: GatewayEventLoops.shared)
    { connection in
      Task { await self.accept(connection) }
    }
    defer { withExtendedLifetime(lease) {} }
    try await withTaskCancellationHandler {
      try await channel.closeFuture.get()
    } onCancel: {
      channel.close(promise: nil)
      Task { await self.stop() }
    }
  }

  private func accept(_ connection: LineConnection) async {
    guard !stopped, connections.count < 128 else {
      await connection.close()
      return
    }
    let id = UUID()
    connections[id] = connection
    let session = GatewaySession(backend: backend) { message in try await connection.send(message) }
    do {
      for try await frame in connection.frames {
        await session.receive(frame)
        if await session.isClosed { break }
      }
    } catch {}
    await session.close()
    await connection.close()
    connections[id] = nil
  }

  private func stop() async {
    stopped = true
    for connection in connections.values { await connection.close() }
  }
}
