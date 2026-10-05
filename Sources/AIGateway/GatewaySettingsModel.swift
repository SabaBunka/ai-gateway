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
  @Published var busy: Set<String> = []
  @Published var serviceStatus = ""
  @Published var loginID: String?
  private let client = ManagementClient()
  private let service = SMAppService.agent(plistName: "com.ai-gateway.service.plist")
  func status() {
    switch service.status {
    case .enabled: serviceStatus = "有効"
    case .requiresApproval: serviceStatus = "システム設定で許可が必要です"
    case .notRegistered: serviceStatus = "未登録"
    case .notFound: serviceStatus = "サービスが見つかりません"
    @unknown default: serviceStatus = "状態不明"
    }
  }
  func register() {
    do {
      if service.status == .notRegistered { try service.register() }
      status()
      reload()
    } catch { message = "サービスを登録できませんでした。署名とバックグラウンド実行の許可を確認してください。" }
  }
  func unregister() {
    do {
      try service.unregister()
      providers = []
      status()
    } catch { message = "サービスを解除できませんでした。" }
  }
  func reload() {
    status()
    run("status") {
      let value = try await self.client.perform("status")
      self.providers = try value["providers"].decode()
      self.settings = try value["settings"].decode()
      let account = value["account"]
      self.account = [account["email"].string, account["planType"].string].compactMap { $0 }.joined(
        separator: " ・ ")
    }
  }
  func refresh(_ provider: String) {
    run(provider) {
      _ = try await self.client.perform(
        "provider.refresh", params: .object(["provider": .string(provider)]))
      self.reload()
    }
  }
  func saveKey(_ provider: String, key: String) {
    run(provider) {
      _ = try await self.client.perform(
        "credentials.save",
        params: .object(["provider": .string(provider), "apiKey": .string(key)]))
      self.reload()
    }
  }
  func saveSettings() {
    let value = settings
    run("settings") {
      _ = try await self.client.perform("settings.save", params: .encode(value))
      self.reload()
    }
  }
  func login() {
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
    run("oauth") {
      _ = try await self.client.perform("oauth.logout")
      self.reload()
    }
  }
  private func run(_ key: String, action: @escaping () async throws -> Void) {
    guard !busy.contains(key) else { return }
    busy.insert(key)
    message = nil
    Task {
      defer { busy.remove(key) }
      do {
        try await action()
        message = "完了しました。"
      } catch { message = GatewayError.sanitized(error).message }
    }
  }
}
