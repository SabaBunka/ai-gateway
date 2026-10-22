import Foundation
import GatewayConfiguration
import GatewayManagement
import GatewayProtocol
import XCTest

@testable import AIGatewayMenuBar
@testable import AIGatewayService
@testable import GatewayCore

private actor UsageBackendFixture: UsageDisplayBackend {
  var settings = UsageDisplaySettings()
  var account: JSONValue = .null
  var reads = 0
  func set(enabled: Bool, connected: Bool) {
    settings.enabled = enabled
    account = connected ? .object(["type": "chatgpt"]) : .null
  }
  func usageDisplaySettings() -> UsageDisplaySettings { settings }
  func accountInfo() -> JSONValue { account }
  func readRateLimits() -> JSONValue {
    reads += 1
    return .object([:])
  }
}

final class UsageDisplayTests: XCTestCase {
  func testMenuBarInstanceLockRejectsDuplicateAndReleasesOnExit() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var first = try MenuBarInstanceLock(directory: directory)
    XCTAssertNotNil(first)
    XCTAssertNil(try MenuBarInstanceLock(directory: directory))
    first = nil
    let replacement = try MenuBarInstanceLock(directory: directory)
    XCTAssertNotNil(replacement)
    XCTAssertFalse(MenuBarLoginItemState.off.registered)
    XCTAssertTrue(MenuBarLoginItemState.requiresApproval.registered)
  }

  func testLoginLaunchedHelperSuppressesServiceLaunch() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let marker = directory.appendingPathComponent("launched")
    let executable = directory.appendingPathComponent("helper")
    try "#!/bin/sh\n/usr/bin/touch '\(marker.path)'\n".write(
      to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let backend = UsageBackendFixture()
    await backend.set(enabled: true, connected: true)
    let controller = UsageDisplayController(backend: backend, executable: executable)
    _ = try await controller.snapshot()
    await controller.reconcile()
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    await controller.stop()
  }

  @MainActor
  func testJapaneseCompositionIsNotSavedOrReplacedByPolling() async throws {
    let model = UsageFormatModel()
    var saved: [String] = []
    model.persist = { saved.append($0) }
    model.beginEditing()
    model.receiveEditorText("にほん", hasMarkedText: true)
    model.accept("ポーリングの値")
    XCTAssertEqual(model.text, UsageDisplayFormat.defaultValue)
    XCTAssertTrue(saved.isEmpty)
    model.receiveEditorText("日本 {5h}", hasMarkedText: false)
    while model.dirty { await Task.yield() }
    model.accept("古い値")
    XCTAssertEqual(model.text, "日本 {5h}")
    XCTAssertEqual(saved, ["日本 {5h}"])
    model.endEditing()
    model.accept("外部で変更された値")
    XCTAssertEqual(model.text, "外部で変更された値")
  }

  @MainActor
  func testFormatAutosaveKeepsLatestEditAndResetUsesDefault() async throws {
    let model = UsageFormatModel()
    var saved: [String] = []
    model.persist = { value in
      saved.append(value)
      try await Task.sleep(for: .milliseconds(30))
    }
    model.edit("最初 {5h}")
    while saved.isEmpty { await Task.yield() }
    model.edit("最後 {week}")
    model.accept("古いサーバー値")
    XCTAssertEqual(model.text, "最後 {week}")
    while model.dirty { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(saved.last, "最後 {week}")
    model.edit(UsageDisplayFormat.defaultValue)
    while model.dirty { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(saved.last, UsageDisplayFormat.defaultValue)
  }

  func testFormatIsSavedIndependentlyAndRendersParameters() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try GatewaySettingsStore(url: directory.appendingPathComponent("settings.json"))
    let initial = try await store.usageDisplayFormat()
    XCTAssertEqual(initial, UsageDisplayFormat.defaultValue)
    try await store.saveUsageDisplayFormat("{week} | {5h}{warning}")
    try await store.saveUsageDisplay(.init())
    var snapshot = UsageDisplaySnapshot(settings: .init(), connected: true, failed: true)
    snapshot.format = try await store.usageDisplayFormat()
    snapshot.fiveHourRemaining = 42
    XCTAssertEqual(snapshot.title, "— | 42% ⚠︎")
    snapshot.format = "\n"
    XCTAssertEqual(snapshot.title, "使用量")
    snapshot.format = "{unknown}"
    XCTAssertEqual(snapshot.title, "{unknown}")
  }

  func testWindowSelectionAndMissingValues() {
    let limits: JSONValue = .object([
      "rateLimitsByLimitId": .object([
        "codex": .object([
          "primary": .object(["windowDurationMins": .number(10080), "usedPercent": .number(25.5)]),
          "secondary": .object(["windowDurationMins": .number(300), "usedPercent": .number(101)]),
        ]),
        "other": .object([
          "primary": .object(["windowDurationMins": .number(300), "usedPercent": .number(0)])
        ]),
      ])
    ])
    let snapshot = UsageDisplaySnapshot(settings: .init(), connected: true, limits: limits)
    XCTAssertEqual(snapshot.fiveHourRemaining, 0)
    XCTAssertEqual(snapshot.weeklyRemaining, 74)
    XCTAssertEqual(UsageDisplaySnapshot(settings: .init(), connected: true).title, "5h 残— / 週 残—")
  }

  func testDisplaySettingsAreIndependentAndValidated() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("settings.json")
    let store = try GatewaySettingsStore(url: url)
    let initial = try await store.usageDisplaySettings()
    XCTAssertFalse(initial.enabled)
    XCTAssertEqual(initial.intervalMinutes, 1)
    var display = initial
    display.enabled = true
    display.intervalMinutes = 20
    try await store.saveUsageDisplay(display)
    try await store.save(GatewaySettings())
    let reopened = try GatewaySettingsStore(url: url)
    let saved = try await reopened.usageDisplaySettings()
    XCTAssertEqual(saved, display)
    display.intervalMinutes = 2
    do {
      try await store.saveUsageDisplay(display)
      XCTFail("未定義の間隔は保存できません")
    } catch {}
    let unchanged = try await store.usageDisplaySettings()
    XCTAssertEqual(unchanged, saved)
  }

  func testHelperStopsWhenDisabledOrDisconnected() async throws {
    try await verifyHelperStops(enabled: false, connected: true)
    try await verifyHelperStops(enabled: true, connected: false)
  }
  private func verifyHelperStops(enabled: Bool, connected: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("helper")
    let pidFile = directory.appendingPathComponent("pid")
    // 認証・UIに触れず、実際の子プロセスの寿命だけを確認します。
    try "#!/bin/sh\necho $$ > '\(pidFile.path)'\nexec /bin/sleep 30\n".write(
      to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let backend = UsageBackendFixture()
    let controller = UsageDisplayController(backend: backend, executable: executable)
    await controller.reconcile()
    XCTAssertFalse(FileManager.default.fileExists(atPath: pidFile.path))
    await backend.set(enabled: true, connected: false)
    await controller.reconcile()
    XCTAssertFalse(FileManager.default.fileExists(atPath: pidFile.path))
    await backend.set(enabled: true, connected: true)
    await controller.reconcile()
    for _ in 0..<100 {
      if FileManager.default.fileExists(atPath: pidFile.path) { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let pid = try XCTUnwrap(
      Int32(
        String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
      ))
    defer { if kill(pid, 0) == 0 { kill(pid, SIGKILL) } }
    XCTAssertEqual(kill(pid, 0), 0)
    await controller.reconcile()
    let reads = await backend.reads
    XCTAssertEqual(reads, 1)
    await backend.set(enabled: enabled, connected: connected)
    await controller.reconcile()
    for _ in 0..<100 {
      if kill(pid, 0) != 0 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertNotEqual(kill(pid, 0), 0)
    await controller.reconcile()
    let readsAfterStop = await backend.reads
    XCTAssertEqual(readsAfterStop, reads)
  }
}
