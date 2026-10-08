import AppKit
import Foundation
import GatewayManagement
import GatewayProtocol
import ServiceManagement

@MainActor
final class GatewaySettingsModel: ObservableObject {
  @Published var settings = GatewaySettings() {
    didSet {
      guard !applyingRemoteSettings, settings != oldValue else { return }
      settingsRevision += 1
      settingsSaver.schedule(settings)
    }
  }
  @Published private(set) var settingsSaveState = GatewaySettingsSaveState.idle
  var hasUnsavedSettings: Bool { settingsSaver.hasUnsavedChanges }
  @Published var providers: [GatewayProvider] = []
  @Published var account = ""
  @Published var message: String?
  @Published private(set) var messageIsError = false
  @Published private(set) var codexConfiguredPath = ""
  @Published private(set) var codexResolvedPath: String?
  @Published private(set) var codexPathAutomatic = true
  @Published var busy: Set<String> = []
  @Published var serviceStatus = ""
  @Published var loginID: String?
  @Published private(set) var serviceConnection = GatewayServiceConnectionState.unconfirmed
  var serviceReady: Bool { registrationStatus == .enabled && serviceConnection == .connected }
  private let client = ManagementClient()
  private let service = SMAppService.agent(plistName: "com.ai-gateway.service.plist")
  private var applyingRemoteSettings = false
  private var settingsRevision = 0
  private let performOverride: ((String, JSONValue) async throws -> JSONValue)?
  private let statusOverride: (() -> SMAppService.Status)?
  private var registrationStatus: SMAppService.Status { statusOverride?() ?? service.status }

  init(
    perform: ((String, JSONValue) async throws -> JSONValue)? = nil,
    status: (() -> SMAppService.Status)? = nil
  ) {
    self.performOverride = perform
    self.statusOverride = status
  }

  private func perform(_ method: String, params: JSONValue = .object([:])) async throws -> JSONValue
  {
    if let performOverride { return try await performOverride(method, params) }
    return try await client.perform(method, params: params)
  }
  private lazy var settingsSaver: GatewaySettingsAutosaver = {
    let saver = GatewaySettingsAutosaver { [weak self] value in
      guard let self, self.registrationStatus == .enabled else { throw GatewayError.disconnected }
      _ = try await self.perform("settings.save", params: .encode(value))
      let status = try await self.perform("status")
      try self.applyStatus(status, updateSettings: false)
    }
    saver.onStateChange = { [weak self] state in self?.settingsSaveState = state }
    return saver
  }()
  func status() {
    serviceStatus = serviceConnection.description(registration: registrationStatus)
  }
  func register() {
    message = nil
    messageIsError = false
    do {
      let current = try GatewayServiceRegistration.enable(service)
      status()
      if current == .enabled {
        reload()
      } else if current == .requiresApproval {
        message = "システム設定でAI Gatewayのバックグラウンド実行を許可してから「状態を更新」を押してください。"
      } else {
        messageIsError = true
        message = "サービスの登録を確認できません。アプリ内のサービス実行ファイルと署名を確認してください。"
      }
    } catch {
      status()
      if registrationStatus == .requiresApproval {
        SMAppService.openSystemSettingsLoginItems()
        message = "システム設定でAI Gatewayのバックグラウンド実行を許可してから「状態を更新」を押してください。"
      } else {
        messageIsError = true
        message = serviceError("サービスを登録できませんでした", error: error)
      }
    }
  }
  func unregister() {
    if hasUnsavedSettings {
      Task {
        if await flushSettings() { unregister() }
      }
      return
    }
    do {
      try service.unregister()
      serviceConnection = .unconfirmed
      providers = []
      account = ""
      codexResolvedPath = nil
      status()
      messageIsError = false
      message = "サービスを停止・解除しました。"
    } catch {
      messageIsError = true
      message = serviceError("サービスを解除できませんでした", error: error)
    }
  }
  func reload() {
    status()
    guard registrationStatus == .enabled else {
      serviceConnection = .unconfirmed
      status()
      providers = []
      account = ""
      codexResolvedPath = nil
      messageIsError = false
      message =
        registrationStatus == .requiresApproval
        ? "システム設定でAI Gatewayのバックグラウンド実行を許可してください。"
        : "「サービスを有効にする」を押して共有サービスを登録してください。"
      return
    }
    let revision = settingsRevision
    let savedAtStart = settingsSaver.savedSettings
    run("status") {
      let value = try await self.perform("status")
      guard revision == self.settingsRevision,
        savedAtStart == self.settingsSaver.savedSettings
      else { return }
      try self.applyStatus(value, updateSettings: true)
    }
  }
  private func applyStatus(_ value: JSONValue, updateSettings: Bool) throws {
    if updateSettings && settingsSaver.hasUnsavedChanges { return }
    providers = try value["providers"].decode()
    if updateSettings {
      let configuration: GatewaySettings = try value["settings"].decode()
      if settingsSaver.acceptRemote(configuration) {
        applyingRemoteSettings = true
        settings = configuration
        applyingRemoteSettings = false
      }
    }
    let executable = value["codexExecutable"]
    codexConfiguredPath = executable["configuredPath"].string ?? ""
    codexResolvedPath = executable["resolvedPath"].string
    codexPathAutomatic = executable["automatic"].bool ?? true
    let account = value["account"]
    self.account = [account["email"].string, account["planType"].string].compactMap { $0 }.joined(
      separator: " ・ ")
  }
  func refresh(_ provider: String) {
    guard requireServiceConnection() else { return }
    run(provider) {
      _ = try await self.perform(
        "provider.refresh", params: .object(["provider": .string(provider)]))
      self.reload()
    }
  }
  func saveKey(_ provider: String, key: String) {
    guard requireServiceConnection() else { return }
    run(provider) {
      _ = try await self.perform(
        "credentials.save",
        params: .object(["provider": .string(provider), "apiKey": .string(key)]))
      self.reload()
    }
  }
  func retrySettingsSave() {
    settingsSaver.retry()
  }
  func flushSettings() async -> Bool {
    await settingsSaver.flush()
  }
  func login() {
    guard requireServiceConnection() else { return }
    run("oauth") {
      let value = try await self.perform("oauth.login")
      guard let raw = value["authUrl"].string, let url = URL(string: raw),
        let id = value["loginId"].string
      else { throw GatewayError.invalidParams }
      self.loginID = id
      guard NSWorkspace.shared.open(url) else {
        _ = try? await self.perform(
          "oauth.cancel", params: .object(["loginID": .string(id)]))
        self.loginID = nil
        throw GatewayError("browser_unavailable", "ブラウザを開けませんでした。")
      }
      defer { self.loginID = nil }
      _ = try await self.perform("oauth.wait", params: .object(["loginID": .string(id)]))
      self.reload()
    }
  }
  func cancelLogin() {
    guard let loginID else { return }
    run("oauth.cancel") {
      _ = try await self.perform(
        "oauth.cancel", params: .object(["loginID": .string(loginID)]))
    }
  }
  func logout() {
    guard requireServiceConnection() else { return }
    run("oauth") {
      _ = try await self.perform("oauth.logout")
      self.reload()
    }
  }
  private func serviceError(_ action: String, error: Error) -> String {
    let failure = error as NSError
    return "\(action)（\(failure.domain): \(failure.code)）。アプリの配置、署名、バックグラウンド実行の許可を確認してください。"
  }
  private func requireServiceConnection() -> Bool {
    guard serviceReady else {
      messageIsError = true
      message = "共有サービスに接続できていません。先に「状態を更新」で接続を確認してください。"
      return false
    }
    return true
  }
  private func run(_ key: String, action: @escaping () async throws -> Void) {
    guard !busy.contains(key) else { return }
    busy.insert(key)
    message = nil
    messageIsError = false
    if key == "status" {
      serviceConnection = .connecting
      status()
    }
    Task {
      defer { busy.remove(key) }
      do {
        try await action()
        if key == "status" {
          serviceConnection = .connected
          status()
        }
        messageIsError = false
        message = "完了しました。"
      } catch {
        messageIsError = true
        let failure = GatewayError.sanitized(error)
        if key == "status"
          || ["management_timeout", "disconnected", "signature_required"].contains(failure.kind)
        {
          serviceConnection = .failed
          providers = []
          account = ""
          codexResolvedPath = nil
          status()
        }
        message = failure.message
      }
    }
  }
}
