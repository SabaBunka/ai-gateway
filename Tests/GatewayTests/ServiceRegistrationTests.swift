import Foundation
import GatewayProtocol
import XCTest

@testable import GatewayManagement

final class ServiceRegistrationTests: XCTestCase {
  @MainActor
  func test起動直後の接続遅延は再試行し登録を維持する() async throws {
    var probes = 0
    try await GatewayServiceRegistration.ensureReady(
      status: { .enabled },
      health: {
        probes += 1
        if probes < 3 { throw GatewayError.disconnected }
      },
      reregister: { XCTFail("起動できるサービスを再登録しないこと") }, pause: {})
    XCTAssertEqual(probes, 3)
  }

  @MainActor
  func test登録済みで起動できない場合は解除完了を待って一度だけ再登録する() async throws {
    var events: [String] = []
    var repaired = false
    try await GatewayServiceRegistration.ensureReady(
      status: { .enabled },
      health: {
        events.append("health")
        if !repaired { throw GatewayError.disconnected }
      },
      reregister: {
        events.append("unregister")
        await Task.yield()
        events.append("register")
        repaired = true
      }, pause: {})
    XCTAssertEqual(events, ["health", "health", "health", "unregister", "register", "health"])
  }

  @MainActor
  func test再登録後も応答しない場合は修復を繰り返さず終了する() async {
    var probes = 0
    var repairs = 0
    let timeout = GatewayError("management_timeout", "応答待ちが時間切れになりました。")
    do {
      try await GatewayServiceRegistration.ensureReady(
        status: { .enabled },
        health: {
          probes += 1
          throw timeout
        }, reregister: { repairs += 1 }, pause: {})
      XCTFail("接続失敗を通知すること")
    } catch { XCTAssertEqual(error as? GatewayError, timeout) }
    XCTAssertEqual(probes, 6)
    XCTAssertEqual(repairs, 1)
  }

  @MainActor
  func test許可待ちや登録解除へ変化したら接続確認と再登録を止める() async throws {
    for stopped: GatewayServiceRegistrationStatus in [.requiresApproval, .notRegistered] {
      var current = GatewayServiceRegistrationStatus.enabled
      var probes = 0
      try await GatewayServiceRegistration.ensureReady(
        status: { current },
        health: {
          probes += 1
          throw GatewayError.disconnected
        }, reregister: { XCTFail("許可待ちや解除済みなら再登録しないこと") },
        pause: { current = stopped })
      XCTAssertEqual(probes, 1)
    }
    var current = GatewayServiceRegistrationStatus.enabled
    var probes = 0
    try await GatewayServiceRegistration.ensureReady(
      status: { current },
      health: {
        probes += 1
        throw GatewayError.disconnected
      }, reregister: { current = .requiresApproval }, pause: {})
    XCTAssertEqual(probes, 3, "再登録で許可が必要になったら接続を続けないこと")
  }

  @MainActor
  func test署名エラーでは再試行や再登録をしない() async {
    let failure = GatewayError("signature_required", "コード署名を検証できません。")
    do {
      try await GatewayServiceRegistration.ensureReady(
        status: { .enabled }, health: { throw failure },
        reregister: { XCTFail("署名エラーを再登録で回避しないこと") },
        pause: { XCTFail("署名エラーを再試行しないこと") })
      XCTFail("署名エラーを通知すること")
    } catch { XCTAssertEqual(error as? GatewayError, failure) }
  }

  @MainActor
  func test接続待ちのキャンセルで再登録を行わない() async {
    let task = Task {
      try await GatewayServiceRegistration.ensureReady(
        status: { .enabled }, health: { throw GatewayError.disconnected },
        reregister: { XCTFail("キャンセル後は再登録しないこと") },
        pause: {
          withUnsafeCurrentTask { $0?.cancel() }
        })
    }
    do {
      try await task.value
      XCTFail("キャンセルを通知すること")
    } catch { XCTAssertTrue(error is CancellationError) }
  }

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
