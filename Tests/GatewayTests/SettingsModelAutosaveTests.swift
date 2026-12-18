import GatewayConfiguration
import GatewayManagement
import GatewayProtocol
import XCTest

@testable import AIGatewayConsole

@MainActor
private final class SettingsManagementFixture {
  var settings = GatewaySettings()
  var saves = 0
  var failSaving = false
  var methods: [String] = []
  var discoveringProviders = false
  var providers: [GatewayProvider] = []
  var credentialStatuses: JSONValue = .object([:])
  var onStatus: (() -> Void)?
  func perform(_ method: String, params: JSONValue) throws -> JSONValue {
    methods.append(method)
    if method == "settings.save" {
      if failSaving { throw GatewayError.disconnected }
      settings = try params.decode()
      saves += 1
      return .object([:])
    }
    onStatus?()
    return .object([
      "settings": try .encode(settings), "providers": try .encode(providers), "account": .null,
      "providerDiscoveryInProgress": .bool(discoveringProviders),
      "credentialStatuses": credentialStatuses,
      "codexExecutable": .object([
        "configuredPath": .string(settings.codexPath), "resolvedPath": .string(settings.codexPath),
        "automatic": .bool(settings.codexPath.isEmpty),
      ]),
    ])
  }
}

final class SettingsModelAutosaveTests: XCTestCase {
  @MainActor
  func testNTP停止中でも許可アドレスを追加して保存できる() async throws {
    let fixture = SettingsManagementFixture()
    let model = GatewaySettingsModel(
      perform: { try fixture.perform($0, params: $1) }, status: { .enabled })
    model.reload()
    try await waitForStatus(model)
    XCTAssertTrue(model.serviceReady)
    XCTAssertNil(model.addNTPAddress("192.168.1.220"))
    XCTAssertNil(model.addNTPAddress(" １９２．１６８．１．２１　"))
    XCTAssertNotNil(model.addNTPAddress(" 192.168.1.220\n"))
    XCTAssertNotNil(model.addNTPAddress("192.168.1."))
    let saved = await model.flushSettings()
    XCTAssertTrue(saved)
    XCTAssertEqual(fixture.settings.ntp?.allowedAddresses, ["192.168.1.220", "192.168.1.21"])
    XCTAssertEqual(fixture.settings.ntp?.enabled, false)
  }

  @MainActor
  func testサービスの起動確認が終わるまで接続確認中を維持する() async throws {
    let fixture = SettingsManagementFixture()
    var completeReadiness: CheckedContinuation<Void, Error>?
    let model = GatewaySettingsModel(
      perform: { try fixture.perform($0, params: $1) }, status: { .enabled },
      readiness: {
        try await withCheckedThrowingContinuation { completeReadiness = $0 }
      })
    model.reload()
    for _ in 0..<100 {
      if completeReadiness != nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let continuation = try XCTUnwrap(completeReadiness)
    XCTAssertEqual(model.serviceConnection, .connecting)
    XCTAssertEqual(model.serviceStatus, "登録済み・接続確認中")
    XCTAssertFalse(model.serviceReady)
    XCTAssertTrue(fixture.methods.isEmpty)
    model.reload()
    model.register()
    model.unregister()
    continuation.resume()
    try await waitForStatus(model)
    XCTAssertTrue(model.serviceReady)
    XCTAssertEqual(model.serviceStatus, "稼働中")
    XCTAssertEqual(fixture.methods, ["status"])
  }

  @MainActor
  func test起動確認失敗後は状態更新で再確認する() async throws {
    let fixture = SettingsManagementFixture()
    var attempts = 0
    let model = GatewaySettingsModel(
      perform: { try fixture.perform($0, params: $1) }, status: { .enabled },
      readiness: {
        attempts += 1
        if attempts == 1 { throw GatewayError.disconnected }
      })
    model.reload()
    try await waitForStatus(model)
    XCTAssertEqual(model.serviceConnection, .failed)
    XCTAssertTrue(fixture.methods.isEmpty)
    model.reload()
    try await waitForStatus(model)
    XCTAssertTrue(model.serviceReady)
    XCTAssertEqual(attempts, 2)
    XCTAssertEqual(fixture.methods, ["status"])
  }

  @MainActor
  func test起動確認中に許可待ちになったら失敗表示へ変更しない() async throws {
    let fixture = SettingsManagementFixture()
    var current = GatewayServiceRegistrationStatus.enabled
    let model = GatewaySettingsModel(
      perform: { try fixture.perform($0, params: $1) }, status: { current },
      readiness: { current = .requiresApproval })
    model.reload()
    try await waitForStatus(model)
    XCTAssertFalse(model.serviceReady)
    XCTAssertEqual(model.serviceConnection, .unconfirmed)
    XCTAssertEqual(model.serviceStatus, "システム設定で許可が必要です")
    XCTAssertFalse(model.messageIsError)
    XCTAssertTrue(fixture.methods.isEmpty)
  }

  @MainActor
  private func waitForStatus(_ model: GatewaySettingsModel) async throws {
    for _ in 0..<100 {
      if !model.busy.contains("status") { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("状態取得が完了すること")
  }

  @MainActor
  func test認証待ちから拒否へ変わってもサービス接続を維持する() async throws {
    let fixture = SettingsManagementFixture()
    fixture.credentialStatuses = .object(["gemini": .object(["state": .string("checking")])])
    let model = GatewaySettingsModel(
      perform: { try fixture.perform($0, params: $1) }, status: { .enabled })
    model.reload()
    try await waitForStatus(model)
    XCTAssertTrue(model.serviceReady)
    XCTAssertTrue(model.providerDiscoveryInProgress)
    fixture.credentialStatuses = .object([
      "gemini": .object([
        "state": .string("failed"), "error": .string("認証が拒否されました。"),
      ])
    ])
    for _ in 0..<100 {
      if !model.providerDiscoveryInProgress { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(model.serviceReady)
    XCTAssertFalse(model.providerDiscoveryInProgress)
    XCTAssertEqual(model.credentialStatuses["gemini"]["state"].string, "failed")
  }

  @MainActor
  func testモデル一覧ボタンの条件とチェック変更の即時保存() async throws {
    let fixture = SettingsManagementFixture()
    fixture.providers = [
      .init(
        id: "openai", name: "OpenAI", configured: true, connected: true,
        models: [.init(id: "first"), .init(id: "second")])
    ]
    var preference = ProviderPreferences()
    preference.model = "first"
    preference.reasoningEffort = "medium"
    fixture.settings.providers["openai"] = preference
    let model = GatewaySettingsModel(
      perform: { try fixture.perform($0, params: $1) }, status: { .enabled })
    XCTAssertFalse(model.canConfigureModels(for: "openai"))
    model.reload()
    try await waitForStatus(model)
    XCTAssertTrue(model.canConfigureModels(for: "openai"))
    model.providers[0].connected = false
    XCTAssertFalse(model.canConfigureModels(for: "openai"))
    model.providers[0].connected = true
    model.providers[0].models = []
    XCTAssertFalse(model.canConfigureModels(for: "openai"))
    model.providers = fixture.providers
    model.busy.insert("openai")
    XCTAssertFalse(model.canConfigureModels(for: "openai"))
    model.busy.remove("openai")
    model.settings.codexPath = "/edited/codex"
    try await Task.sleep(for: .milliseconds(10))
    XCTAssertEqual(fixture.saves, 0, "文字入力はまとめて保存すること")
    model.setModelsEnabled(["first"], enabled: false, provider: "openai")
    for _ in 0..<50 {
      if fixture.saves > 0 { break }
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertEqual(fixture.saves, 1, "保存操作なしで反映すること")
    XCTAssertEqual(fixture.settings.providers["openai"]?.modelVisibility, ["first": false])
    XCTAssertEqual(model.settings.providers["openai"]?.model, "")
    XCTAssertEqual(model.settings.providers["openai"]?.reasoningEffort, "")
    XCTAssertEqual(model.providers[0].models.count, 2, "解除後も一覧へ戻せること")
    model.setModelsEnabled(["first", "second"], enabled: false, provider: "openai")
    let allDisabled = await model.flushSettings()
    XCTAssertTrue(allDisabled)
    XCTAssertEqual(
      fixture.settings.providers["openai"]?.modelVisibility,
      ["first": false, "second": false])
    model.setModelsEnabled(["first", "second"], enabled: true, provider: "openai")
    let allEnabled = await model.flushSettings()
    XCTAssertTrue(allEnabled)
    XCTAssertNil(fixture.settings.providers["openai"]?.modelVisibility)
  }

  @MainActor
  func test起動時の接続確認結果を自動反映し未保存の編集を保持する() async throws {
    let fixture = SettingsManagementFixture()
    fixture.discoveringProviders = true
    fixture.providers = [.init(id: "oauth", name: "ChatGPT サブスク")]
    let model = GatewaySettingsModel(
      perform: { try fixture.perform($0, params: $1) }, status: { .enabled })
    model.reload()
    try await waitForStatus(model)
    XCTAssertTrue(model.serviceReady)
    XCTAssertTrue(model.providerDiscoveryInProgress)
    XCTAssertFalse(try XCTUnwrap(model.providers.first).connected)

    fixture.failSaving = true
    model.message = "表示中のメッセージ"
    model.settings.codexPath = "/edited/codex"
    fixture.providers[0].configured = true
    fixture.providers[0].connected = true
    fixture.providers[0].models = [.init(id: "discovered-model")]
    fixture.discoveringProviders = false
    fixture.onStatus = { [weak model] in
      XCTAssertEqual(model?.serviceReady, true, "自動更新中もサービスを稼働中として扱うこと")
      XCTAssertEqual(model?.message, "表示中のメッセージ", "自動更新の開始時にメッセージを消さないこと")
    }
    for _ in 0..<200 {
      if !model.providerDiscoveryInProgress { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertFalse(model.providerDiscoveryInProgress)
    XCTAssertTrue(model.serviceReady)
    XCTAssertEqual(model.message, "表示中のメッセージ", "自動更新の完了時にメッセージを置き換えないこと")
    XCTAssertTrue(try XCTUnwrap(model.providers.first).connected)
    XCTAssertEqual(model.providers.first?.models.first?.id, "discovered-model")
    XCTAssertEqual(model.settings.codexPath, "/edited/codex")
    XCTAssertTrue(model.hasUnsavedSettings)
    XCTAssertEqual(fixture.methods.filter { $0 == "status" }.count, 2)
    let methods = fixture.methods
    try await Task.sleep(for: .milliseconds(600))
    XCTAssertEqual(fixture.methods, methods, "確認完了後は自動取得を続けないこと")
    fixture.failSaving = false
    let saved = await model.flushSettings()
    XCTAssertTrue(saved)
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
    XCTAssertFalse(model.serviceReady)
    model.reload()
    try await waitForStatus(model)
    XCTAssertTrue(model.serviceReady)
    XCTAssertEqual(model.settings, fixture.settings)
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

  @MainActor
  func testConsole終了は最後の編集を保存して管理操作を追加しない() async throws {
    let fixture = SettingsManagementFixture()
    let model = GatewaySettingsModel(
      perform: { try fixture.perform($0, params: $1) }, status: { .enabled })
    model.reload()
    try await waitForStatus(model)
    fixture.methods = []
    model.settings.codexPath = "/final/codex"
    let delegate = GatewayConsoleApplicationDelegate()
    delegate.settingsModel = model
    delegate.showConsole = { XCTFail("保存成功時にはConsoleを開き直さないこと") }
    var reply: Bool?
    await delegate.finishTermination { reply = $0 }
    XCTAssertEqual(reply, true)
    XCTAssertFalse(model.hasUnsavedSettings)
    XCTAssertEqual(fixture.settings.codexPath, "/final/codex")
    XCTAssertEqual(fixture.methods, ["settings.save", "status"])
  }

  @MainActor
  func testConsole終了時の保存失敗は編集を保持して画面を戻す() async throws {
    let fixture = SettingsManagementFixture()
    let model = GatewaySettingsModel(
      perform: { try fixture.perform($0, params: $1) }, status: { .enabled })
    model.reload()
    try await waitForStatus(model)
    fixture.failSaving = true
    model.settings.codexPath = "/pending/codex"
    let delegate = GatewayConsoleApplicationDelegate()
    delegate.settingsModel = model
    var reply: Bool?
    var reopened = false
    delegate.showConsole = {
      XCTAssertEqual(reply, false)
      reopened = true
    }
    await delegate.finishTermination { reply = $0 }
    XCTAssertEqual(reply, false)
    XCTAssertTrue(reopened)
    XCTAssertTrue(model.hasUnsavedSettings)
    XCTAssertEqual(model.settings.codexPath, "/pending/codex")
    fixture.failSaving = false
    await delegate.finishTermination { reply = $0 }
    XCTAssertEqual(reply, true)
    XCTAssertFalse(model.hasUnsavedSettings)
    XCTAssertEqual(fixture.settings.codexPath, "/pending/codex")
  }

}
