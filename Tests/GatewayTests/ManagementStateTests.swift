import Foundation
import ServiceManagement
import XCTest

@testable import GatewayManagement

final class ManagementStateTests: XCTestCase {
  func testサービスと設定アプリから同じバンドルを特定する() throws {
    let app = URL(fileURLWithPath: "/private/tmp/Gateway Test.app", isDirectory: true)
    for name in ["AIGateway", "AIGatewayService"] {
      XCTAssertEqual(
        try GatewayCodeIdentity.applicationURL(
          executable: app.appendingPathComponent("Contents/MacOS/\(name)")), app)
    }
  }

  func testアプリ外の実行ファイルは管理接続を許可しない() {
    XCTAssertThrowsError(
      try GatewayCodeIdentity.applicationURL(executable: URL(fileURLWithPath: "/usr/bin/true")))
  }

  func test登録成功だけでは稼働中と表示しない() {
    XCTAssertEqual(
      GatewayServiceConnectionState.unconfirmed.description(registration: .enabled),
      "登録済み（接続未確認）")
    XCTAssertEqual(
      GatewayServiceConnectionState.connecting.description(registration: .enabled),
      "登録済み・接続確認中")
    XCTAssertEqual(
      GatewayServiceConnectionState.failed.description(registration: .enabled),
      "登録済み・接続失敗")
    XCTAssertEqual(
      GatewayServiceConnectionState.connected.description(registration: .enabled), "稼働中")
  }

  func test登録解除や許可待ちを古い接続成功より優先する() {
    XCTAssertEqual(
      GatewayServiceConnectionState.connected.description(registration: .notRegistered), "未登録")
    XCTAssertEqual(
      GatewayServiceConnectionState.connected.description(registration: .requiresApproval),
      "システム設定で許可が必要です")
  }
}
