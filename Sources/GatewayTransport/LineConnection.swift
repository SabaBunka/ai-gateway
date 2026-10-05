import Darwin
import Foundation
import GatewayProtocol
import NIOCore
import NIOPosix

private struct LineDecoder: ByteToMessageDecoder {
  typealias InboundOut = ByteBuffer
  mutating func decode(context: ChannelHandlerContext, buffer: inout ByteBuffer) throws
    -> DecodingState
  {
    guard let newline = buffer.readableBytesView.firstIndex(of: 10) else {
      guard buffer.readableBytes <= GatewayConstants.maxFrameBytes else {
        throw GatewayError.invalidParams
      }
      return .needMoreData
    }
    let length = newline - buffer.readerIndex
    guard length <= GatewayConstants.maxFrameBytes else { throw GatewayError.invalidParams }
    let frame = buffer.readSlice(length: length)!
    buffer.moveReaderIndex(forwardBy: 1)
    context.fireChannelRead(wrapInboundOut(frame))
    return .continue
  }
}

private final class FrameHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = ByteBuffer
  let continuation: AsyncThrowingStream<Data, Error>.Continuation
  init(_ continuation: AsyncThrowingStream<Data, Error>.Continuation) {
    self.continuation = continuation
  }
  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    let buffer = unwrapInboundIn(data)
    let result = continuation.yield(Data(buffer.readableBytesView))
    if case .dropped = result {
      continuation.finish(throwing: GatewayError("overloaded", "受信バッファの上限に達しました。"))
      context.close(promise: nil)
    }
  }
  func channelInactive(context: ChannelHandlerContext) { continuation.finish() }
  func errorCaught(context: ChannelHandlerContext, error: Error) {
    continuation.finish(throwing: GatewayError.disconnected)
    context.close(promise: nil)
  }
}

public final class LineConnection: @unchecked Sendable {
  public let frames: AsyncThrowingStream<Data, Error>
  private let channel: Channel
  private init(channel: Channel, frames: AsyncThrowingStream<Data, Error>) {
    self.channel = channel
    self.frames = frames
  }

  private static func install(on channel: Channel, checkPeer: Bool = true) -> EventLoopFuture<
    LineConnection
  > {
    var continuation: AsyncThrowingStream<Data, Error>.Continuation!
    let frames = AsyncThrowingStream<Data, Error>(bufferingPolicy: .bufferingOldest(64)) {
      continuation = $0
    }
    let handler = FrameHandler(continuation)
    guard let socket = channel as? SocketOptionProvider else {
      return channel.eventLoop.makeFailedFuture(GatewayError.disconnected)
    }
    let credentials: EventLoopFuture<xucred> =
      checkPeer
      ? socket.unsafeGetSocketOption(level: SOL_LOCAL, name: LOCAL_PEERCRED)
      : channel.eventLoop.makeSucceededFuture(
        {
          var value = xucred()
          value.cr_uid = getuid()
          return value
        }())
    return credentials.flatMap { credentials in
      guard credentials.cr_uid == getuid() else {
        return channel.eventLoop.makeFailedFuture(GatewayError("forbidden", "接続元のユーザーが一致しません。"))
      }
      do {
        try channel.pipeline.syncOperations.addHandlers(
          ByteToMessageHandler(LineDecoder()), handler)
        return channel.eventLoop.makeSucceededFuture(
          LineConnection(channel: channel, frames: frames))
      } catch { return channel.eventLoop.makeFailedFuture(error) }
    }
  }

  public static func connect(path: String = GatewayPaths.socket, group: EventLoopGroup) async throws
    -> LineConnection
  {
    try GatewayPaths.validateSocket(path)
    var installed: EventLoopFuture<LineConnection>?
    let channel = try await ClientBootstrap(group: group)
      .connectTimeout(.seconds(5))
      .channelOption(
        ChannelOptions.writeBufferWaterMark, value: .init(low: 64 * 1024, high: 1024 * 1024)
      )
      .channelInitializer { channel in
        let result = install(on: channel, checkPeer: false)
        installed = result
        return result.map { _ in () }
      }.connect(unixDomainSocketPath: path).get()
    guard let installed else {
      try? await channel.close().get()
      throw GatewayError.disconnected
    }
    guard let socket = channel as? SocketOptionProvider else { throw GatewayError.disconnected }
    let credentials: xucred = try await socket.unsafeGetSocketOption(
      level: SOL_LOCAL, name: LOCAL_PEERCRED
    ).get()
    guard credentials.cr_uid == getuid() else {
      try? await channel.close().get()
      throw GatewayError.disconnected
    }
    return try await installed.get()
  }

  public func send<T: Encodable>(_ message: T) async throws {
    var bytes = try JSONEncoder().encode(message)
    guard bytes.count <= GatewayConstants.maxFrameBytes else { throw GatewayError.invalidParams }
    bytes.append(10)
    let data = bytes
    try await channel.eventLoop.flatSubmit { () -> EventLoopFuture<Void> in
      guard self.channel.isActive else {
        return self.channel.eventLoop.makeFailedFuture(GatewayError.disconnected)
      }
      guard self.channel.isWritable else {
        self.channel.close(promise: nil)
        return self.channel.eventLoop.makeFailedFuture(
          GatewayError("overloaded", "送信バッファの上限に達しました。"))
      }
      var buffer = self.channel.allocator.buffer(capacity: data.count)
      buffer.writeBytes(data)
      return self.channel.writeAndFlush(buffer)
    }.get()
  }

  public func close() async { try? await channel.close().get() }

  public static func listen(
    path: String, group: EventLoopGroup,
    accepted: @escaping @Sendable (LineConnection) -> Void
  ) async throws -> Channel {
    let channel = try await ServerBootstrap(group: group)
      .serverChannelOption(ChannelOptions.backlog, value: 128)
      .childChannelOption(
        ChannelOptions.writeBufferWaterMark, value: .init(low: 64 * 1024, high: 1024 * 1024)
      )
      .childChannelInitializer { channel in
        install(on: channel).map { connection in accepted(connection) }
      }.bind(unixDomainSocketPath: path).get()
    guard chmod(path, 0o600) == 0 else {
      try? await channel.close().get()
      throw GatewayError.disconnected
    }
    return channel
  }
}

public enum GatewayEventLoops {
  /// クライアントの要求ごとにスレッドプールを作らず、プロセス内で共有します。
  public static let shared = MultiThreadedEventLoopGroup(numberOfThreads: 2)
}
