import SwiftUI

@main
struct AIGatewayApp: App {
  @StateObject private var settingsModel = GatewaySettingsModel()
  @NSApplicationDelegateAdaptor(GatewayApplicationDelegate.self) private var applicationDelegate
  init() {
    #if DEBUG
      if CommandLine.arguments.contains("--verify-service")
        || CommandLine.arguments.contains("--restart-service")
      {
        // 同梱された設定アプリと実際のLaunchAgentで接続状態を検証します。
        Task { @MainActor in
          let model = GatewaySettingsModel()
          if CommandLine.arguments.contains("--restart-service") {
            model.unregister()
            model.register()
          } else {
            model.reload()
          }
          while model.busy.contains("status") {
            try? await Task.sleep(for: .milliseconds(50))
          }
          print("共有サービス: \(model.serviceStatus)")
          if let message = model.message { print(message) }
          exit(model.serviceReady ? 0 : 1)
        }
      }
    #endif
  }
  var body: some Scene {
    WindowGroup("AI Gateway") {
      #if DEBUG
        if CommandLine.arguments.contains("--verify-service")
          || CommandLine.arguments.contains("--restart-service")
        {
          EmptyView()
        } else {
          GatewaySettingsView(model: settingsModel)
            .onAppear { applicationDelegate.settingsModel = settingsModel }
        }
      #else
        GatewaySettingsView(model: settingsModel)
          .onAppear { applicationDelegate.settingsModel = settingsModel }
      #endif
    }
    .defaultSize(width: 650, height: 750)
  }
}

@MainActor
final class GatewayApplicationDelegate: NSObject, NSApplicationDelegate {
  weak var settingsModel: GatewaySettingsModel?
  private var terminating = false

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let settingsModel, settingsModel.hasUnsavedSettings else { return .terminateNow }
    guard !terminating else { return .terminateLater }
    terminating = true
    // 入力直後の終了でも、最後の変更を保存してから終了します。
    Task {
      let saved = await settingsModel.flushSettings()
      terminating = false
      sender.reply(toApplicationShouldTerminate: saved)
    }
    return .terminateLater
  }
}
