import Darwin
import Foundation
import GatewayConfiguration

/// ソケット、設定と統計はすべて専用の直列キュー上で扱う。
public final class NTPServer: @unchecked Sendable {
  private let queue = DispatchQueue(label: "com.ai-gateway.ntp", qos: .utility)
  private let port: UInt16
  private var source: DispatchSourceRead?
  private var retry: DispatchWorkItem?
  private var allowed: Set<UInt32> = []
  private var recentRequests: [UInt32: [ContinuousClock.Instant]] = [:]
  private var status = NTPStatus()

  public init(port: UInt16 = 123) { self.port = port }
  deinit {
    source?.cancel()
    retry?.cancel()
  }

  public func apply(_ settings: NTPSettings) {
    queue.sync {
      allowed =
        settings.enabled && settings.isValid
        ? Set(settings.allowedAddresses.compactMap(NTPSettings.address)) : []
      recentRequests = recentRequests.filter { allowed.contains($0.key) }
      if allowed.isEmpty {
        stopListening()
        status.error = nil
      } else if source == nil {
        listen()
      }
    }
  }

  public func snapshot() -> NTPStatus {
    var result = queue.sync { status }
    result.addresses = Self.localAddresses()
    return result
  }

  private func stopListening() {
    retry?.cancel()
    retry = nil
    source?.cancel()
    source = nil
    status.running = false
  }

  private func failed(_ code: Int32) {
    stopListening()
    status.error =
      code == EADDRINUSE ? "UDP \(port) はほかのアプリが使用中です。" : "UDP \(port) の通信に失敗しました（\(code)）。"
    let item = DispatchWorkItem { [weak self] in self?.listen() }
    retry = item
    queue.asyncAfter(deadline: .now() + 15, execute: item)
  }

  private func listen() {
    retry?.cancel()
    retry = nil
    guard !allowed.isEmpty, source == nil else { return }
    let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    guard fd >= 0 else {
      failed(errno)
      return
    }
    // INADDR_ANYで待ち受け、復帰後やアドレス変更後も同じソケットを使う。
    var local = sockaddr_in()
    local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    local.sin_family = sa_family_t(AF_INET)
    local.sin_port = port.bigEndian
    let bound = withUnsafePointer(to: &local) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0
    else {
      let code = errno
      close(fd)
      failed(code)
      return
    }
    let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    reader.setCancelHandler { close(fd) }
    reader.setEventHandler { [weak self] in self?.receive(fd) }
    source = reader
    status.running = true
    status.error = nil
    reader.resume()
  }

  private func receive(_ fd: Int32) {
    guard source?.handle == UInt(fd) else { return }
    // 余分な1バイトで長すぎるパケットを検出する。連続受信中も設定変更を処理できるようにする。
    var packet = [UInt8](repeating: 0, count: 49)
    for _ in 0..<32 {
      var peer = sockaddr_in()
      var size = socklen_t(MemoryLayout<sockaddr_in>.size)
      let length = withUnsafeMutablePointer(to: &peer) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          recvfrom(fd, &packet, 49, 0, $0, &size)
        }
      }
      if length < 0 {
        let code = errno
        if code != EAGAIN && code != EINTR { failed(code) }
        return
      }
      let ip = peer.sin_addr.s_addr
      guard length == 48, allowed.contains(ip), peer.sin_port != 0 else { continue }
      let received = Date()
      let now = ContinuousClock.now
      // 短時間に複数回測定するクライアントを許容し、同一IPへの応答は毎秒8件までにする。
      let recent = recentRequests[ip, default: []].filter { now - $0 < .seconds(1) }
      guard recent.count < 8 else { continue }
      guard
        let reply = SNTP.response(
          to: Array(packet.prefix(length)), received: received, sent: Date())
      else { continue }
      recentRequests[ip] = recent + [now]
      let count = withUnsafePointer(to: &peer) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          sendto(fd, reply, reply.count, 0, $0, size)
        }
      }
      if count == reply.count {
        status.error = nil
        status.responseCount += 1
        status.lastResponse = Date()
      } else {
        status.error = "時刻の送信に失敗しました。Macのローカルネットワークへのアクセス許可と接続を確認してください。"
      }
    }
  }

  private static func localAddresses() -> [String] {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0 else { return [] }
    defer { freeifaddrs(head) }
    var list = head
    var result = Set<String>()
    while let item = list?.pointee {
      list = item.ifa_next
      guard item.ifa_flags & UInt32(IFF_UP | IFF_LOOPBACK) == UInt32(IFF_UP),
        let address = item.ifa_addr, address.pointee.sa_family == AF_INET
      else { continue }
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      if getnameinfo(
        address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
        NI_NUMERICHOST) == 0
      {
        result.insert(String(cString: host))
      }
    }
    return result.sorted()
  }
}
