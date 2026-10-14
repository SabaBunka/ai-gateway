import Foundation
import XCTest

@testable import GatewayManagement

final class ServiceRegistrationTests: XCTestCase {
  @MainActor
  func test登録記録がない初回状態から登録を実行する() throws {
    for initial: GatewayServiceRegistrationStatus in [.notFound, .notRegistered] {
      var current = initial
      var registrations = 0
      let result = try GatewayServiceRegistration.enable(
        status: { current },
        register: {
          registrations += 1
          current = .enabled
        }, openSettings: { XCTFail("許可済みなら設定を開かないこと") })
      XCTAssertEqual(registrations, 1)
      XCTAssertEqual(result, .enabled)
    }
  }

  @MainActor
  func test登録後に許可が必要ならシステム設定へ案内する() throws {
    var current = GatewayServiceRegistrationStatus.notFound
    var opened = false
    let result = try GatewayServiceRegistration.enable(
      status: { current }, register: { current = .requiresApproval },
      openSettings: { opened = true })
    XCTAssertEqual(result, .requiresApproval)
    XCTAssertTrue(opened)
  }

  @MainActor
  func test許可待ちは重複登録せず設定を開く() throws {
    var opened = false
    let result = try GatewayServiceRegistration.enable(
      status: { .requiresApproval }, register: { XCTFail("重複登録しないこと") },
      openSettings: { opened = true })
    XCTAssertEqual(result, .requiresApproval)
    XCTAssertTrue(opened)
  }

  @MainActor
  func test有効なサービスを重複登録しない() throws {
    let result = try GatewayServiceRegistration.enable(
      status: { .enabled }, register: { XCTFail("重複登録しないこと") },
      openSettings: { XCTFail("設定を開かないこと") })
    XCTAssertEqual(result, .enabled)
  }

  @MainActor
  func test初回登録のエラーを握りつぶさない() {
    let expected = NSError(domain: "SMAppServiceErrorDomain", code: 1)
    XCTAssertThrowsError(
      try GatewayServiceRegistration.enable(
        status: { .notFound }, register: { throw expected },
        openSettings: { XCTFail("登録失敗時には許可済みとみなさないこと") })
    ) { error in
      XCTAssertEqual(error as NSError, expected)
    }
  }
}
