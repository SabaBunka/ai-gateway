import GatewayManagement
import GatewayProtocol
import XCTest

@MainActor
private final class SettingsWriter {
  var values: [GatewaySettings] = []
  var blockFirst = false
  private var started: CheckedContinuation<Void, Never>?
  private var release: CheckedContinuation<Void, Never>?

  func save(_ value: GatewaySettings) async {
    values.append(value)
    if blockFirst && values.count == 1 {
      await withCheckedContinuation { continuation in
        release = continuation
        started?.resume()
        started = nil
      }
    }
  }
  func waitForFirstSave() async {
    if !values.isEmpty { return }
    await withCheckedContinuation { started = $0 }
  }
  func finishFirstSave() {
    release?.resume()
    release = nil
  }
}

final class SettingsAutosaveTests: XCTestCase {
  private func configuration(_ path: String) -> GatewaySettings {
    var value = GatewaySettings()
    value.codexPath = path
    return value
  }

  @MainActor
  func test連続した入力を最後の設定だけにまとめて保存する() async {
    let writer = SettingsWriter()
    let saver = GatewaySettingsAutosaver(delay: .milliseconds(10)) { await writer.save($0) }
    saver.schedule(configuration("/a"))
    saver.schedule(configuration("/ab"))
    saver.schedule(configuration("/abc"))
    let saved = await saver.flush()
    XCTAssertTrue(saved)
    XCTAssertEqual(writer.values.map(\.codexPath), ["/abc"])
    XCTAssertEqual(saver.state, .saved)
  }

  @MainActor
  func test保存中の追加編集も順番に反映する() async {
    let writer = SettingsWriter()
    writer.blockFirst = true
    let saver = GatewaySettingsAutosaver(delay: .milliseconds(1)) { await writer.save($0) }
    saver.schedule(configuration("/first"))
    await writer.waitForFirstSave()
    saver.schedule(configuration("/last"))
    writer.finishFirstSave()
    let saved = await saver.flush()
    XCTAssertTrue(saved)
    XCTAssertEqual(writer.values.map(\.codexPath), ["/first", "/last"])
    XCTAssertEqual(saver.savedSettings?.codexPath, "/last")
  }

  @MainActor
  func test保存中に元へ戻しても最後の値を保存する() async {
    let writer = SettingsWriter()
    writer.blockFirst = true
    let saver = GatewaySettingsAutosaver(delay: .milliseconds(1)) { await writer.save($0) }
    saver.acceptRemote(configuration("/original"))
    saver.schedule(configuration("/changed"))
    await writer.waitForFirstSave()
    saver.schedule(configuration("/original"))
    writer.finishFirstSave()
    let saved = await saver.flush()
    XCTAssertTrue(saved)
    XCTAssertEqual(writer.values.map(\.codexPath), ["/changed", "/original"])
  }

  @MainActor
  func test失敗した変更を保持して再試行できる() async {
    var attempts = 0
    let saver = GatewaySettingsAutosaver(delay: .milliseconds(1)) { _ in
      attempts += 1
      if attempts == 1 { throw GatewayError.disconnected }
    }
    saver.schedule(configuration("/pending"))
    let failed = await saver.flush()
    XCTAssertFalse(failed)
    XCTAssertTrue(saver.hasUnsavedChanges)
    guard case .failed = saver.state else { return XCTFail("保存失敗を表示すること") }
    XCTAssertFalse(saver.acceptRemote(configuration("/old")))
    saver.retry()
    let saved = await saver.flush()
    XCTAssertTrue(saved)
    XCTAssertEqual(attempts, 2)
    XCTAssertEqual(saver.savedSettings?.codexPath, "/pending")
  }

  @MainActor
  func test状態取得で保存待ちの編集を上書きしない() async {
    let writer = SettingsWriter()
    let saver = GatewaySettingsAutosaver(delay: .milliseconds(1)) { await writer.save($0) }
    XCTAssertTrue(saver.acceptRemote(configuration("/old")))
    saver.schedule(configuration("/edited"))
    XCTAssertFalse(saver.acceptRemote(configuration("/old")))
    let saved = await saver.flush()
    XCTAssertTrue(saved)
    XCTAssertEqual(saver.savedSettings?.codexPath, "/edited")
  }

  @MainActor
  func test保存済みの設定は再保存しない() async {
    let writer = SettingsWriter()
    let saver = GatewaySettingsAutosaver(delay: .milliseconds(1)) { await writer.save($0) }
    saver.acceptRemote(configuration("/same"))
    saver.schedule(configuration("/same"))
    let saved = await saver.flush()
    XCTAssertTrue(saved)
    XCTAssertTrue(writer.values.isEmpty)
  }
}
