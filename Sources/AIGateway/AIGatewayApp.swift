import SwiftUI

@main
struct AIGatewayApp: App {
  var body: some Scene {
    WindowGroup("AI Gateway") { GatewaySettingsView() }
      .defaultSize(width: 650, height: 750)
  }
}
