import AppKit
import Foundation
import GatewayConfiguration
import GatewayManagement
import GatewayProtocol

@MainActor
final class GatewaySettingsModel: ObservableObject {
  @Published var settings = GatewaySettings() {
    didSet {
      guard !applyingRemoteSettings, settings != oldValue else { return }
      settingsRevision += 1
      let visibilityChanged =
        settings.providers.mapValues(\.modelVisibility)
        != oldValue.providers.mapValues(\.modelVisibility)
      settingsSaver.schedule(
        settings, immediately: visibilityChanged || settings.ntp != oldValue.ntp)
    }
  }
  private var usageDisplayRevision = 0
  @Published private(set) var usageDisplaySettings = UsageDisplaySettings()
  @Published private(set) var usageDisplaySaving = false
  @Published private(set) var usageDisplayError: String?
  @Published private(set) var usageDisplayLoaded = false

  func addNTPAddress(_ input: String) -> String? {
    let address = input.trimmingCharacters(in: .whitespacesAndNewlines)
      .folding(options: .widthInsensitive, locale: nil)
    guard NTPSettings.address(address) != nil else {
      return "IPv4アドレスを入力してください（例 192.168.1.100）。"
    }
    var value = settings.ntp ?? NTPSettings()
    guard !value.allowedAddresses.contains(address) else {
      return "このIPv4アドレスはすでに登録されています。"
    }
    value.allowedAddresses.append(address)
    settings.ntp = value
    return nil
  }

  func ntpStatus() async throws -> NTPStatus {
    try await perform("ntp.status").decode()
  }

  func observeUsageDisplay() async {
    while !Task.isCancelled {
      if serviceReady, !usageDisplaySaving {
        do {
          let revision = usageDisplayRevision
          let value = try await client.usageDisplaySettings()
          if !usageDisplaySaving && revision == usageDisplayRevision {
            usageDisplaySettings = value
            usageDisplayLoaded = true
          }
        } catch { usageDisplayLoaded = false }
      }
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
    }
  }
  func saveUsageDisplay(_ value: UsageDisplaySettings) {
    guard serviceReady, !usageDisplaySaving else { return }
    usageDisplayRevision += 1
    usageDisplaySaving = true
    usageDisplayError = nil
    Task {
      defer { usageDisplaySaving = false }
      do {
        _ = try await perform("usageDisplay.save", params: .encode(value))
        usageDisplaySettings = value
      } catch { usageDisplayError = "使用量表示の設定を保存できませんでした。再試行してください。" }
    }
  }
  @Published private(set) var settingsSaveState = GatewaySettingsSaveState.idle
  var hasUnsavedSettings: Bool { settingsSaver.hasUnsavedChanges || usageDisplaySaving }
  @Published var modelSettingsProvider = "oauth"
  @Published var providers: [GatewayProvider] = []
  @Published var account = ""
  @Published private(set) var credentialStatuses: JSONValue = .object([:])
  @Published var message: String?
  @Published private(set) var messageIsError = false
  @Published private(set) var codexConfiguredPath = ""
  @Published private(set) var codexResolvedPath: String?
  @Published private(set) var codexPathAutomatic = true
  @Published var busy: Set<String> = []
  @Published var serviceStatus = ""
  @Published var loginID: String?
  @Published private(set) var serviceConnection = GatewayServiceConnectionState.unconfirmed
  @Published private(set) var providerDiscoveryInProgress = false
  var serviceReady: Bool { registrationStatus == .enabled && serviceConnection == .connected }
  private let client = ManagementClient()
  private let service = GatewayServiceRegistration()
  private var applyingRemoteSettings = false
  private var settingsRevision = 0
  private var providerDiscoveryTask: Task<Void, Never>?
  private let performOverride: ((String, JSONValue) async throws -> JSONValue)?
  private let statusOverride: (() -> GatewayServiceRegistrationStatus)?
  private let readinessOverride: (() async throws -> Void)?
  private var registrationStatus: GatewayServiceRegistrationStatus {
    statusOverride?() ?? service.status
  }

  init(
    perform: ((String, JSONValue) async throws -> JSONValue)? = nil,
    status: (() -> GatewayServiceRegistrationStatus)? = nil,
    readiness: (() async throws -> Void)? = nil
  ) {
    self.performOverride = perform
    self.statusOverride = status
    self.readinessOverride = readiness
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
    guard !busy.contains("status") else { return }
    message = nil
    messageIsError = false
    do {
      let current = try service.enable()
      status()
      if current == .enabled {
        reload()
      } else if current == .requiresApproval {
        message = "システム設定の「ログイン項目」で「AI Gateway Console.app」のバックグラウンド動作を許可してから「状態を更新」を押してください。"
      } else {
        messageIsError = true
        message = "サービスの登録を確認できません。アプリ内のサービス実行ファイルと署名を確認してください。"
      }
    } catch {
      status()
      if registrationStatus == .requiresApproval {
        GatewayServiceRegistration.openSystemSettings()
        message = "システム設定の「ログイン項目」で「AI Gateway Console.app」のバックグラウンド動作を許可してから「状態を更新」を押してください。"
      } else {
        messageIsError = true
        message = serviceError("サービスを登録できませんでした", error: error)
      }
    }
  }
  func unregister() {
    guard !busy.contains("status") else { return }
    if hasUnsavedSettings {
      Task {
        if await flushSettings() { unregister() }
      }
      return
    }
    do {
      try service.disable()
      updateProviderDiscovery(false)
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
  func reload(showFeedback: Bool = true) {
    status()
    guard registrationStatus == .enabled else {
      updateProviderDiscovery(false)
      serviceConnection = .unconfirmed
      status()
      providers = []
      account = ""
      codexResolvedPath = nil
      messageIsError = false
      message =
        registrationStatus == .requiresApproval
        ? "システム設定の「ログイン項目」で「AI Gateway Console.app」のバックグラウンド動作を許可してください。"
        : "「サービスを有効にする」を押して共有サービスを登録してください。"
      return
    }
    let revision = settingsRevision
    let savedAtStart = settingsSaver.savedSettings
    run("status", showFeedback: showFeedback) {
      if self.serviceConnection != .connected {
        if let readiness = self.readinessOverride {
          try await readiness()
        } else if self.performOverride == nil {
          try await self.service.ensureReady { try await self.client.health() }
        }
      }
      guard self.registrationStatus == .enabled else { return }
      let value = try await self.perform("status")
      guard self.registrationStatus == .enabled else { return }
      try self.applyStatus(
        value,
        updateSettings: revision == self.settingsRevision
          && savedAtStart == self.settingsSaver.savedSettings)
    }
  }
  private func applyStatus(_ value: JSONValue, updateSettings: Bool) throws {
    let discoveringProviders: Bool = try value["providerDiscoveryInProgress"].decode()
    providers = try value["providers"].decode()
    credentialStatuses = value["credentialStatuses"]
    if updateSettings && !settingsSaver.hasUnsavedChanges {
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
    let checkingCredentials = ["openai", "gemini"].contains {
      credentialStatuses[$0]["state"].string == "checking"
    }
    updateProviderDiscovery(discoveringProviders || checkingCredentials)
  }
  private func updateProviderDiscovery(_ inProgress: Bool) {
    providerDiscoveryTask?.cancel()
    providerDiscoveryTask = nil
    providerDiscoveryInProgress = inProgress
    guard inProgress else { return }
    providerDiscoveryTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
      self?.reload(showFeedback: false)
    }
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
  func canConfigureModels(for provider: String) -> Bool {
    serviceReady && providers.contains { $0.id == provider && $0.connected && !$0.models.isEmpty }
      && !busy.contains(provider)
  }

  func setModelsEnabled(_ ids: [String], enabled: Bool, provider: String) {
    var preference = settings.providers[provider] ?? ProviderPreferences()
    var visibility = preference.modelVisibility ?? [:]
    for id in ids { visibility[id] = enabled ? nil : false }
    preference.modelVisibility = visibility.isEmpty ? nil : visibility
    if !enabled && ids.contains(preference.model) {
      preference.model = ""
      preference.reasoningEffort = ""
    }
    settings.providers[provider] = preference
  }

  func retrySettingsSave() {
    settingsSaver.retry()
  }
  func flushSettings() async -> Bool {
    while usageDisplaySaving { try? await Task.sleep(for: .milliseconds(50)) }
    return await settingsSaver.flush() && usageDisplayError == nil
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
  private func run(
    _ key: String, showFeedback: Bool = true, action: @escaping () async throws -> Void
  ) {
    guard !busy.contains(key) else { return }
    busy.insert(key)
    if showFeedback {
      message = nil
      messageIsError = false
    }
    if key == "status" && serviceConnection != .connected {
      serviceConnection = .connecting
      status()
    }
    Task {
      defer { busy.remove(key) }
      do {
        try await action()
        if key == "status" {
          guard registrationStatus == .enabled else {
            reload(showFeedback: showFeedback)
            return
          }
          serviceConnection = .connected
          status()
        }
        if showFeedback {
          messageIsError = false
          message = "完了しました。"
        }
      } catch {
        messageIsError = true
        let failure = GatewayError.sanitized(error)
        if key == "status"
          || ["disconnected", "signature_required"].contains(failure.kind)
        {
          updateProviderDiscovery(false)
          serviceConnection = .failed
          providers = []
          account = ""
          codexResolvedPath = nil
          status()
        }
        message = failure.message
        if key != "status", serviceReady { reload(showFeedback: false) }
      }
    }
  }
}
