import SwiftUI

@main
struct AIGatewayApp: App {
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
          GatewaySettingsView()
        }
      #else
        GatewaySettingsView()
      #endif
    }
    .defaultSize(width: 650, height: 750)
  }
}
