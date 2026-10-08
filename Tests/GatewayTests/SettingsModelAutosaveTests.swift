import GatewayManagement
import GatewayProtocol
import XCTest

@testable import AIGateway

@MainActor
private final class SettingsManagementFixture {
  var settings = GatewaySettings()
  var saves = 0
  func perform(_ method: String, params: JSONValue) throws -> JSONValue {
    if method == "settings.save" {
      settings = try params.decode()
      saves += 1
      return .object([:])
    }
    return .object([
      "settings": try .encode(settings), "providers": .array([]), "account": .null,
      "codexExecutable": .object([
        "configuredPath": .string(settings.codexPath), "resolvedPath": .string(settings.codexPath),
        "automatic": .bool(settings.codexPath.isEmpty),
      ]),
    ])
  }
}

final class SettingsModelAutosaveTests: XCTestCase {
  @MainActor
  private func waitForStatus(_ model: GatewaySettingsModel) async throws {
    for _ in 0..<100 {
      if !model.busy.contains("status") { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("状態取得が完了すること")
  }

  @MainActor
  func test保存済み設定の読み込みで再保存せず推論設定を維持する() async throws {
    let fixture = SettingsManagementFixture()
    var preference = ProviderPreferences()
    preference.model = "saved-model"
    preference.reasoningEffort = "medium"
    fixture.settings.providers["oauth"] = preference
    fixture.settings.codexPath = "/stored/codex"
    let model = GatewaySettingsModel(
      perform: { try fixture.perform($0, params: $1) }, status: { .enabled })
    model.reload()
    try await waitForStatus(model)
    XCTAssertEqual(model.settings, fixture.settings)
    XCTAssertEqual(model.settings.providers["oauth"]?.reasoningEffort, "medium")
    XCTAssertFalse(model.hasUnsavedSettings)
    XCTAssertEqual(fixture.saves, 0)
    XCTAssertEqual(model.settingsSaveState, .saved)
  }

  @MainActor
  func testパス編集を自動保存し状態更新で元へ戻さない() async throws {
    let fixture = SettingsManagementFixture()
    fixture.settings.codexPath = "/original/codex"
    let model = GatewaySettingsModel(
      perform: { try fixture.perform($0, params: $1) }, status: { .enabled })
    model.reload()
    try await waitForStatus(model)
    model.settings.codexPath = "/edited/codex"
    model.reload()
    try await waitForStatus(model)
    XCTAssertEqual(model.settings.codexPath, "/edited/codex")
    let saved = await model.flushSettings()
    XCTAssertTrue(saved)
    XCTAssertEqual(fixture.saves, 1)
    XCTAssertEqual(fixture.settings.codexPath, "/edited/codex")
    XCTAssertEqual(model.codexConfiguredPath, "/edited/codex")
    XCTAssertEqual(model.settingsSaveState, .saved)
  }
}
