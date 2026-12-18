import SwiftUI

@main
struct AIGatewayConsoleApp: App {
  @StateObject private var settingsModel = GatewaySettingsModel()
  @NSApplicationDelegateAdaptor(GatewayConsoleApplicationDelegate.self) private
    var applicationDelegate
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
    Window("AI Gateway Console", id: "console") {
      #if DEBUG
        if CommandLine.arguments.contains("--verify-service")
          || CommandLine.arguments.contains("--restart-service")
        {
          EmptyView()
        } else {
          GatewayConsoleContent(model: settingsModel, applicationDelegate: applicationDelegate)
        }
      #else
        GatewayConsoleContent(model: settingsModel, applicationDelegate: applicationDelegate)
      #endif
    }
    .defaultSize(width: 650, height: 750)
    Window("NTPサーバー", id: "ntp") {
      NTPSettingsView(model: settingsModel)
    }
    .defaultSize(width: 480, height: 500)
    Window("使用可能モデル一覧", id: "models") {
      GatewayModelSettingsView(model: settingsModel)
    }
    .defaultSize(width: 620, height: 560)
  }
}

private struct GatewayConsoleContent: View {
  @ObservedObject var model: GatewaySettingsModel
  let applicationDelegate: GatewayConsoleApplicationDelegate
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    GatewaySettingsView(model: model)
      .onAppear {
        applicationDelegate.settingsModel = model
        applicationDelegate.showConsole = { openWindow(id: "console") }
      }
  }
}

@MainActor
final class GatewayConsoleApplicationDelegate: NSObject, NSApplicationDelegate {
  weak var settingsModel: GatewaySettingsModel?
  var showConsole: (() -> Void)?
  private var terminating = false

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let settingsModel, settingsModel.hasUnsavedSettings else { return .terminateNow }
    guard !terminating else { return .terminateLater }
    terminating = true
    // 入力直後の終了でも、最後の変更を保存してから終了します。
    Task { await finishTermination { sender.reply(toApplicationShouldTerminate: $0) } }
    return .terminateLater
  }

  func finishTermination(reply: (Bool) -> Void) async {
    let saved = await settingsModel?.flushSettings() ?? true
    terminating = false
    reply(saved)
    // 最後のウィンドウを閉じた後でも、保存失敗時には編集と再試行の画面を戻します。
    if !saved { showConsole?() }
  }
}
