import Darwin
import Foundation
import GatewayProtocol

/// サービスや手動操作から重複して起動されても、表示プロセスは一つだけにします。
public final class MenuBarInstanceLock {
  private let descriptor: Int32
  public init?(
    directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "com.ai-gateway.menubar")
  ) throws {
    if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw GatewayError.disconnected }
    var info = stat()
    guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
      info.st_uid == getuid(), info.st_mode & 0o777 == 0o700
    else { throw GatewayError.disconnected }
    let fd = open(
      directory.appendingPathComponent("instance.lock").path,
      O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw GatewayError.disconnected }
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_uid == getuid(), info.st_mode & 0o777 == 0o600
    else {
      close(fd)
      throw GatewayError.disconnected
    }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      let busy = errno == EWOULDBLOCK
      close(fd)
      if busy { return nil }
      throw GatewayError.disconnected
    }
    descriptor = fd
  }
  deinit { close(descriptor) }
}
