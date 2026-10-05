import Foundation
import GatewayProtocol
import XCTest

@testable import GatewayCore

private final class StreamURLProtocol: URLProtocol {
  private let lock = NSLock()
  private var stopped = false
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let response = HTTPURLResponse(
      url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "text/event-stream"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    let body =
      request.url!.path == "/long"
      ? String(repeating: "data: {\"text\":\"長\"}\n\n", count: 100)
      : "data: {\"text\":\"日本語\"}\r\n\r\ndata: {\"text\":\"次\"}\n\n"
    deliver(Array(body.utf8), offset: 0)
  }
  private func deliver(_ bytes: [UInt8], offset: Int) {
    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self] in
      guard let self else { return }
      self.lock.lock()
      let stopped = self.stopped
      self.lock.unlock()
      guard !stopped else { return }
      guard offset < bytes.count else {
        self.client?.urlProtocolDidFinishLoading(self)
        return
      }
      let end = min(offset + 7, bytes.count)
      self.client?.urlProtocol(self, didLoad: Data(bytes[offset..<end]))
      self.deliver(bytes, offset: end)
    }
  }
  override func stopLoading() {
    lock.lock()
    stopped = true
    lock.unlock()
  }
}

private actor HTTPEvents {
  var values: [JSONValue] = []
  func append(_ value: JSONValue) { values.append(value) }
}

final class SessionHTTPTests: XCTestCase {
  private func http() -> SessionHTTP {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StreamURLProtocol.self]
    return SessionHTTP(session: URLSession(configuration: configuration))
  }
  func test実URLSessionの分割streamを順序通り配送する() async throws {
    let http = http()
    let received = HTTPEvents()
    try await http.events(URLRequest(url: URL(string: "https://fixture.invalid/short")!)) {
      await received.append($0)
    }
    let values = await received.values
    XCTAssertEqual(values.map { $0["text"].string }, ["日本語", "次"])
  }
  func testHTTP要求のcancelで共有セッションを終了しない() async throws {
    let http = http()
    let received = HTTPEvents()
    let long = Task {
      try await http.events(URLRequest(url: URL(string: "https://fixture.invalid/long")!)) { _ in }
    }
    try await Task.sleep(for: .milliseconds(15))
    async let short: Void = http.events(
      URLRequest(url: URL(string: "https://fixture.invalid/short")!)
    ) { await received.append($0) }
    long.cancel()
    do {
      try await long.value
      XCTFail("対象のHTTP要求を中止すること")
    } catch {}
    try await short
    let values = await received.values
    XCTAssertEqual(values.count, 2)
  }
}
