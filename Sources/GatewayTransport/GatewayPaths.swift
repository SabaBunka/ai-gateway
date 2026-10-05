import Darwin
import Foundation
import GatewayProtocol

public enum GatewayPaths {
  public static var socket: String { "/private/tmp/ai-gateway-\(getuid())/gateway.sock" }
  public static var support: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("AI Gateway", isDirectory: true)
  }

  public static func validateDirectory(_ path: String, create: Bool) throws {
    if create {
      if mkdir(path, 0o700) != 0 && errno != EEXIST { throw GatewayError.disconnected }
    }
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
      info.st_uid == getuid(), info.st_mode & 0o777 == 0o700
    else { throw GatewayError("unsafe_path", "Gatewayの保存先またはソケットのアクセス権が不正です。") }
  }

  public static func validateSocket(_ path: String) throws {
    try validateDirectory(
      URL(fileURLWithPath: path).deletingLastPathComponent().path, create: false)
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK,
      info.st_uid == getuid(), info.st_mode & 0o777 == 0o600
    else { throw GatewayError.disconnected }
  }
}

/// flockはプロセスの所有権だけに使い、AI要求の実行を直列化しません。
public final class SocketLease: @unchecked Sendable {
  private let descriptor: Int32
  private let path: String
  public init(path: String) throws {
    self.path = path
    let directory = URL(fileURLWithPath: path).deletingLastPathComponent().path
    try GatewayPaths.validateDirectory(directory, create: true)
    let descriptor = open(
      directory + "/service.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw GatewayError.disconnected }
    self.descriptor = descriptor
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_uid == getuid(),
      info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o777 == 0o600,
      flock(descriptor, LOCK_EX | LOCK_NB) == 0
    else {
      close(descriptor)
      throw GatewayError("already_running", "Gatewayは既に起動中か、ロックファイルが不正です。")
    }
    if lstat(path, &info) == 0 {
      guard info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFSOCK else {
        close(descriptor)
        throw GatewayError("unsafe_path", "ソケットの保存先が不正です。")
      }
      guard unlink(path) == 0 else {
        close(descriptor)
        throw GatewayError.disconnected
      }
    } else if errno != ENOENT {
      close(descriptor)
      throw GatewayError.disconnected
    }
  }

  deinit {
    unlink(path)
    close(descriptor)
  }
}
