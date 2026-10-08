import AppKit
import GatewayProtocol
import ServiceManagement
import SwiftUI

struct GatewaySettingsView: View {
  @StateObject private var model = GatewaySettingsModel()
  @State private var selected = "oauth"
  @State private var apiKey = ""
  private var provider: GatewayProvider? { model.providers.first { $0.id == selected } }
  private var preference: Binding<ProviderPreferences> {
    Binding(
      get: { model.settings.providers[selected] ?? ProviderPreferences() },
      set: { model.settings.providers[selected] = $0 })
  }
  var body: some View {
    Form {
      Section("共有サービス") {
        LabeledContent("状態", value: model.serviceStatus)
        HStack {
          Button("サービスを有効にする") { model.register() }
          Button("状態を更新") { model.reload() }
          Button("システム設定") { SMAppService.openSystemSettingsLoginItems() }
          Button("サービスを停止・解除") { model.unregister() }
        }
        if model.busy.contains("status") { ProgressView("サービスに接続中") }
        if let message = model.message { Text(message).textSelection(.enabled) }
        Text("同一MacのアプリからAI接続を共有します。認証情報はクライアントへ渡しません。")
          .font(.caption).foregroundStyle(.secondary)
      }
      Section("Provider") {
        Picker("接続先", selection: $selected) {
          Text("ChatGPT サブスク").tag("oauth")
          Text("OpenAI API").tag("openai")
          Text("Google Gemini API").tag("gemini")
        }
        LabeledContent("接続", value: provider?.connected == true ? "接続確認済み" : "未確認")
        if selected == "oauth" {
          Text(model.account.isEmpty ? "未ログイン" : model.account)
          HStack {
            Button("ChatGPTでログイン") { model.login() }
            Button("ログアウト") { model.logout() }
            if model.loginID != nil { Button("ログインをキャンセル") { model.cancelLogin() } }
          }
          .disabled(model.busy.contains("oauth") && model.loginID == nil)
          HStack {
            TextField("Codex CLI実行ファイル（空欄は自動検出）", text: $model.settings.codexPath)
            Button("選択…") {
              let panel = NSOpenPanel()
              panel.canChooseDirectories = false
              panel.allowsMultipleSelection = false
              if panel.runModal() == .OK, let url = panel.url {
                model.settings.codexPath = url.path
              }
            }
          }
          Text("Codex CLIを利用します。Gateway専用の保存先とKeychainで認証します。")
            .font(.caption).foregroundStyle(.secondary)
        } else {
          SecureField("新しいAPIキー", text: $apiKey)
          HStack {
            Button("キーを保存・置換") {
              model.saveKey(selected, key: apiKey)
              apiKey = ""
            }.disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("キーを削除") {
              model.saveKey(selected, key: "")
              apiKey = ""
            }
            Text(provider?.configured == true ? "保存済み" : "未設定")
          }.disabled(model.busy.contains(selected))
        }
        Button("接続確認・モデル一覧を更新") { model.refresh(selected) }
          .disabled(model.busy.contains(selected))
      }.disabled(!model.serviceReady)
      Section("共有の既定設定") {
        Toggle("このProviderを有効にする", isOn: preference.enabled)
        Picker("既定モデル", selection: preference.model) {
          Text("Providerの既定値").tag("")
          ForEach(provider?.models ?? []) { entry in Text(entry.name).tag(entry.id) }
          if !preference.wrappedValue.model.isEmpty,
            !(provider?.models ?? []).contains(where: { $0.id == preference.wrappedValue.model })
          {
            Text(preference.wrappedValue.model).tag(preference.wrappedValue.model)
          }
        }
        TextField("モデル識別子の自由入力", text: preference.model)
        Picker("既定推論レベル", selection: preference.reasoningEffort) {
          Text("自動").tag("")
          ForEach(efforts, id: \.self) { Text($0).tag($0) }
        }
        Button("共有設定を保存") { model.saveSettings() }.disabled(model.busy.contains("settings"))
        Text("各アプリでモデルや推論レベルを指定すると、そのアプリの設定を優先します。")
          .font(.caption).foregroundStyle(.secondary)
      }.disabled(!model.serviceReady)
      if !model.busy.isEmpty { ProgressView("処理中") }
    }
    .formStyle(.grouped)
    .frame(minWidth: 650, minHeight: 700)
    .onAppear { model.reload() }
    .onChange(of: selected) { _, _ in apiKey = "" }
    .onChange(of: preference.wrappedValue.model) { _, _ in
      preference.wrappedValue.reasoningEffort = ""
    }
  }
  private var efforts: [String] {
    let id =
      preference.wrappedValue.model.isEmpty ? provider?.defaultModel : preference.wrappedValue.model
    return provider?.models.first { $0.id == id }?.reasoningEfforts ?? []
  }
}
