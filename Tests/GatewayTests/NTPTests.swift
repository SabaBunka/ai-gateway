import GatewayConfiguration
import XCTest

@testable import GatewayNTP

final class NTPTests: XCTestCase {
  func test時刻と要求の送信日時を返す() throws {
    let received = Date(timeIntervalSince1970: 0.5)
    let sent = received.addingTimeInterval(0.25)
    for header: UInt8 in [0x1b, 0x23] {
      var request = [UInt8](repeating: 0, count: 48)
      request[0] = header
      request[40...] = ArraySlice(1...8)
      let reply = try XCTUnwrap(SNTP.response(to: request, received: received, sent: sent))
      XCTAssertEqual(reply.count, 48)
      XCTAssertEqual(reply[0], header + 1)
      XCTAssertEqual(reply[24..<32], request[40...])
      XCTAssertEqual(Array(reply[32..<40]), [0x83, 0xaa, 0x7e, 0x80, 128, 0, 0, 0])
      XCTAssertEqual(Array(reply[40...]), [0x83, 0xaa, 0x7e, 0x80, 192, 0, 0, 0])
    }
    for header: UInt8 in [0x13, 0x24, 0x27] {
      XCTAssertNil(
        SNTP.response(to: [header] + Array(repeating: 0, count: 47), received: received, sent: sent)
      )
    }
    XCTAssertNil(SNTP.response(to: [], received: received, sent: sent))
  }

  func test許可リストと起動停止() {
    let server = NTPServer(port: 0)
    var settings = NTPSettings()
    settings.enabled = true
    server.apply(settings)
    XCTAssertFalse(server.snapshot().running)
    settings.allowedAddresses = ["127.0.0.1", "192.168.0.1"]
    server.apply(settings)
    XCTAssertTrue(server.snapshot().running)
    settings.enabled = false
    server.apply(settings)
    XCTAssertFalse(server.snapshot().running)
    for invalid in ["127.0.0.1", "0.0.0.0", "192.168.0.0/24", "::1", "224.0.0.1"] {
      settings.allowedAddresses = ["127.0.0.1", invalid]
      XCTAssertFalse(settings.isValid)
    }
  }
}
