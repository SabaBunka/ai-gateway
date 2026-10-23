import AppKit
import Foundation
import GatewayConfiguration
import GatewayManagement
import GatewayProtocol
import SwiftUI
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
  @MainActor
  func testDefaultFormatRendersSymbolsBetweenUsageValues() throws {
    _ = NSApplication.shared
    XCTAssertEqual(
      UsageDisplayFormat.defaultValue,
      "{sf:clock}{5h}({5h-reset}) {sf:7.calendar}{week}({w-reset}){warning}"
    )
    for name in ["clock", "7.calendar"] {
      try XCTSkipIf(
        NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil,
        "このmacOSではデフォルト書式のシンボルを利用できません。")
    }
    var snapshot = UsageDisplaySnapshot(settings: .init(), connected: true)
    snapshot.fiveHourRemaining = 42
    snapshot.weeklyRemaining = 74
    let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    let title = UsageStatusTitle.attributed(snapshot.title, font: font)
    XCTAssertEqual(title.string, "\u{fffc}42%(—) \u{fffc}74%(—)")
    var images = 0
    title.enumerateAttribute(.attachment, in: NSRange(location: 0, length: title.length)) {
      value, _, _ in
      guard let attachment = value as? NSTextAttachment else { return }
      images += 1
      XCTAssertNotNil(attachment.image)
      XCTAssertGreaterThan(attachment.bounds.width, 0)
      XCTAssertGreaterThan(attachment.bounds.height, 0)
    }
    XCTAssertEqual(images, 2)
  }

  @MainActor
  func testSymbolRenderingPreservesUnknownNamesAndUnicodeText() {
    let title = UsageStatusTitle.attributed(
      "残😀{sf:clock}42% {sf:ai-gateway-invalid-symbol} {sf:} {unknown}",
      font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
    XCTAssertEqual(
      title.string, "残😀\u{fffc}42% {sf:ai-gateway-invalid-symbol} {sf:} {unknown}")
  }

  @MainActor
  func testFormatFieldReflectsResetWhileEditing() async throws {
    _ = NSApplication.shared
    let model = UsageFormatModel()
    var saved: [String] = []
    model.persist = { saved.append($0) }
    model.edit("変更した書式 {5h}")
    let host = NSHostingView(rootView: UsageFormatTextField(model: model))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 24),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    func textField(in view: NSView) -> NSTextField? {
      if let field = view as? NSTextField { return field }
      return view.subviews.lazy.compactMap { textField(in: $0) }.first
    }
    let field = try XCTUnwrap(textField(in: host))
    XCTAssertEqual(field.stringValue, "変更した書式 {5h}")
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    XCTAssertEqual(editor.string, model.text)
    model.edit(UsageDisplayFormat.defaultValue)
    // SwiftUIの更新を待ち、モデルだけでなく実際の入力欄と編集中の文字列を確認します。
    for _ in 0..<50 {
      host.layoutSubtreeIfNeeded()
      if editor.string == UsageDisplayFormat.defaultValue { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(field.stringValue, UsageDisplayFormat.defaultValue)
    XCTAssertEqual(editor.string, UsageDisplayFormat.defaultValue)
    window.makeFirstResponder(nil)
    while model.dirty { await Task.yield() }
    XCTAssertEqual(saved.last, UsageDisplayFormat.defaultValue)
  }

  @MainActor
  func testEditMenuProvidesCommandShortcutsForResponderChain() throws {
    let menu = makeMenuBarMainMenu()
    let edit = try XCTUnwrap(menu.item(withTitle: "編集")?.submenu)
    for (title, key, action) in [
      ("切り取り", "x", #selector(NSText.cut(_:))),
      ("コピー", "c", #selector(NSText.copy(_:))),
      ("ペースト", "v", #selector(NSText.paste(_:))),
      ("すべてを選択", "a", #selector(NSText.selectAll(_:))),
    ] {
      let item = try XCTUnwrap(edit.item(withTitle: title))
      XCTAssertEqual(item.keyEquivalent, key)
      XCTAssertEqual(item.keyEquivalentModifierMask, .command)
      XCTAssertEqual(item.action, action)
      XCTAssertNil(item.target)
    }
  }

  func testMenuBarInstanceLockRejectsDuplicateAndReleasesOnExit() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var first = try MenuBarInstanceLock(directory: directory)
    XCTAssertNotNil(first)
    XCTAssertNil(try MenuBarInstanceLock(directory: directory))
    first = nil
    let replacement = try MenuBarInstanceLock(directory: directory)
    XCTAssertNotNil(replacement)
  }

  func testConnectedHelperSuppressesDuplicateServiceLaunch() async throws {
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
    XCTAssertEqual(
      UsageDisplaySnapshot(settings: .init(), connected: true).title,
      "{sf:clock}—(—) {sf:7.calendar}—(—)")
  }

  func testResetTimesAreSelectedByWindowAndSurviveSnapshotTransport() throws {
    let calendar = Calendar(identifier: .gregorian)
    let five = try XCTUnwrap(
      calendar.date(from: DateComponents(year: 2026, month: 10, day: 23, hour: 15, minute: 30)))
    let week = try XCTUnwrap(
      calendar.date(from: DateComponents(year: 2026, month: 10, day: 26, hour: 9, minute: 0)))
    let limits: JSONValue = .object([
      "rateLimitsByLimitId": .object([
        "codex": .object([
          "primary": .object([
            "windowDurationMins": .number(10080), "usedPercent": .number(25.5),
            "resetsAt": .number(week.timeIntervalSince1970),
          ]),
          "secondary": .object([
            "windowDurationMins": .number(300), "usedPercent": .number(58),
            "resetsAt": .number(five.timeIntervalSince1970),
          ]),
        ])
      ])
    ])
    let snapshot = UsageDisplaySnapshot(settings: .init(), connected: true, limits: limits)
    var decoded = try JSONDecoder().decode(
      UsageDisplaySnapshot.self, from: JSONEncoder().encode(snapshot))
    XCTAssertEqual(decoded.fiveHourResetAt, five)
    XCTAssertEqual(decoded.weeklyResetAt, week)
    XCTAssertEqual(
      decoded.title, "{sf:clock}42%(15:30) {sf:7.calendar}74%(10/26 09:00)"
    )
    decoded.format = "{w-reset-date}"
    XCTAssertEqual(decoded.title, "10/26")
  }

  func testInvalidResetTimesRemainUnknownWithoutDiscardingRemainingPercent() {
    let limits: JSONValue = .object([
      "rateLimitsByLimitId": .object([
        "codex": .object([
          "primary": .object([
            "windowDurationMins": .number(300), "usedPercent": .number(10), "resetsAt": .null,
          ]),
          "secondary": .object([
            "windowDurationMins": .number(10080), "usedPercent": .number(20),
            "resetsAt": .number(-1),
          ]),
        ])
      ])
    ])
    var snapshot = UsageDisplaySnapshot(settings: .init(), connected: true, limits: limits)
    XCTAssertNil(snapshot.fiveHourResetAt)
    XCTAssertNil(snapshot.weeklyResetAt)
    XCTAssertEqual(
      snapshot.title, "{sf:clock}90%(—) {sf:7.calendar}80%(—)")
    snapshot.format = "{w-reset-date}"
    XCTAssertEqual(snapshot.title, "—")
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
