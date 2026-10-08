import AppKit
import Foundation
import GatewayManagement
import GatewayProtocol
import ServiceManagement

@MainActor
final class GatewaySettingsModel: ObservableObject {
  @Published var settings = GatewaySettings()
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
  var serviceReady: Bool { service.status == .enabled && serviceConnection == .connected }
  private let client = ManagementClient()
  private let service = SMAppService.agent(plistName: "com.ai-gateway.service.plist")
  func status() {
    serviceStatus = serviceConnection.description(registration: service.status)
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
      if service.status == .requiresApproval {
        SMAppService.openSystemSettingsLoginItems()
        message = "システム設定でAI Gatewayのバックグラウンド実行を許可してから「状態を更新」を押してください。"
      } else {
        messageIsError = true
        message = serviceError("サービスを登録できませんでした", error: error)
      }
    }
  }
  func unregister() {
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
    guard service.status == .enabled else {
      serviceConnection = .unconfirmed
      status()
      providers = []
      account = ""
      codexResolvedPath = nil
      messageIsError = false
      message =
        service.status == .requiresApproval
        ? "システム設定でAI Gatewayのバックグラウンド実行を許可してください。"
        : "「サービスを有効にする」を押して共有サービスを登録してください。"
      return
    }
    run("status") {
      let value = try await self.client.perform("status")
      self.providers = try value["providers"].decode()
      self.settings = try value["settings"].decode()
      let executable = value["codexExecutable"]
      self.codexConfiguredPath = executable["configuredPath"].string ?? ""
      self.codexResolvedPath = executable["resolvedPath"].string
      self.codexPathAutomatic = executable["automatic"].bool ?? true
      let account = value["account"]
      self.account = [account["email"].string, account["planType"].string].compactMap { $0 }.joined(
        separator: " ・ ")
    }
  }
  func refresh(_ provider: String) {
    guard requireServiceConnection() else { return }
    run(provider) {
      _ = try await self.client.perform(
        "provider.refresh", params: .object(["provider": .string(provider)]))
      self.reload()
    }
  }
  func saveKey(_ provider: String, key: String) {
    guard requireServiceConnection() else { return }
    run(provider) {
      _ = try await self.client.perform(
        "credentials.save",
        params: .object(["provider": .string(provider), "apiKey": .string(key)]))
      self.reload()
    }
  }
  func saveSettings() {
    guard requireServiceConnection() else { return }
    let value = settings
    run("settings") {
      _ = try await self.client.perform("settings.save", params: .encode(value))
      self.reload()
    }
  }
  func login() {
    guard requireServiceConnection() else { return }
    run("oauth") {
      let value = try await self.client.perform("oauth.login")
      guard let raw = value["authUrl"].string, let url = URL(string: raw),
        let id = value["loginId"].string
      else { throw GatewayError.invalidParams }
      self.loginID = id
      guard NSWorkspace.shared.open(url) else {
        _ = try? await self.client.perform(
          "oauth.cancel", params: .object(["loginID": .string(id)]))
        self.loginID = nil
        throw GatewayError("browser_unavailable", "ブラウザを開けませんでした。")
      }
      defer { self.loginID = nil }
      _ = try await self.client.perform("oauth.wait", params: .object(["loginID": .string(id)]))
      self.reload()
    }
  }
  func cancelLogin() {
    guard let loginID else { return }
    run("oauth.cancel") {
      _ = try await self.client.perform(
        "oauth.cancel", params: .object(["loginID": .string(loginID)]))
    }
  }
  func logout() {
    guard requireServiceConnection() else { return }
    run("oauth") {
      _ = try await self.client.perform("oauth.logout")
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
