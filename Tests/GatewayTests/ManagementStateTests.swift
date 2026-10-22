import Foundation
import XCTest

@testable import GatewayManagement

final class ManagementStateTests: XCTestCase {
  func testサービスと設定アプリから同じバンドルを特定する() throws {
    let app = URL(fileURLWithPath: "/private/tmp/Gateway Test.app", isDirectory: true)
    for name in ["AIGatewayConsole", "AIGatewayService"] {
      XCTAssertEqual(
        try GatewayCodeIdentity.applicationURL(
          executable: app.appendingPathComponent("Contents/MacOS/\(name)")), app)
    }
  }

  func testアプリ外の実行ファイルは管理接続を許可しない() {
    XCTAssertThrowsError(
      try GatewayCodeIdentity.applicationURL(executable: URL(fileURLWithPath: "/usr/bin/true")))
  }

  func test同梱ヘルパーから親アプリを特定する() throws {
    let app = URL(fileURLWithPath: "/private/tmp/Gateway Test.app", isDirectory: true)
    let executable = app.appendingPathComponent(GatewayManagementConstants.menuBarRelativePath)
    let helper = try GatewayCodeIdentity.applicationURL(executable: executable)
    XCTAssertEqual(
      try GatewayCodeIdentity.serviceApplicationURL(application: helper), app)
    XCTAssertEqual(
      try GatewayCodeIdentity.serviceApplicationURL(application: app), app)
    XCTAssertThrowsError(
      try GatewayCodeIdentity.serviceApplicationURL(
        application: URL(fileURLWithPath: "/private/tmp/AIGatewayMenuBar.app")))
  }

}
