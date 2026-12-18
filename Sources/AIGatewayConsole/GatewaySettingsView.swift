import AppKit
import GatewayConfiguration
import GatewayManagement
import GatewayProtocol
import SwiftUI

struct GatewaySettingsView: View {
  @ObservedObject var model: GatewaySettingsModel
  @Environment(\.openWindow) private var openWindow
  @State private var selected = "oauth"
  @State private var apiKey = ""
  private var provider: GatewayProvider? { model.providers.first { $0.id == selected } }
  private var preference: Binding<ProviderPreferences> {
    Binding(
      get: { model.settings.providers[selected] ?? ProviderPreferences() },
      set: { model.settings.providers[selected] = $0 })
  }
  private var modelPreference: Binding<String> {
    Binding(
      get: {
        let id = preference.wrappedValue.model
        return availableModels.contains { $0.id == id } ? id : ""
      },
      set: { model in
        var value = preference.wrappedValue
        guard value.model != model else { return }
        value.model = model
        value.reasoningEffort = ""
        preference.wrappedValue = value
      })
  }
  var body: some View {
    Form {
      Section("AI Gateway Service") {
        GatewayStatusCard(
          title: "サービスの状態", value: model.serviceStatus,
          symbol: model.serviceReady
            ? "checkmark.circle.fill"
            : model.serviceConnection == .failed ? "exclamationmark.triangle.fill" : "clock.fill",
          color: model.serviceReady ? .green : model.serviceConnection == .failed ? .red : .orange,
          isLoading: model.busy.contains("status"))
        HStack {
          Button("サービスを有効にする") { model.register() }
            .disabled(model.busy.contains("status"))
          Button("状態を更新") { model.reload() }
            .disabled(model.busy.contains("status"))
          Button("システム設定") { GatewayServiceRegistration.openSystemSettings() }
          Button("サービスを停止・解除") { model.unregister() }
            .disabled(model.busy.contains("status"))
        }
        LabeledContent("LAN内の時刻同期") {
          Button("NTPサーバー…") { openWindow(id: "ntp") }.disabled(!model.serviceReady)
        }
        if let message = model.message {
          Label(
            message,
            systemImage: model.messageIsError ? "exclamationmark.triangle.fill" : "info.circle.fill"
          )
          .font(.body.weight(.medium))
          .foregroundStyle(model.messageIsError ? Color.red : Color.primary)
          .textSelection(.enabled)
        }
        Text("Consoleを終了してもサービスは動き続けます。認証情報はクライアントへ渡しません。")
          .font(.caption).foregroundStyle(.secondary)
        Text(
          "バックグラウンド動作の許可は、システム設定の「一般」→「ログイン項目」の「アプリのバックグラウンドでのアクティビティ」にある「AI Gateway Console.app」で変更できます。"
        )
        .font(.caption).foregroundStyle(.secondary)
      }
      Section("Provider") {
        Picker("接続先", selection: $selected) {
          Text("ChatGPT サブスク").tag("oauth")
          Text("OpenAI API").tag("openai")
          Text("Google Gemini API").tag("gemini")
        }
        HStack(alignment: .top, spacing: 12) {
          GatewayStatusCard(
            title: "Provider接続", value: connectionLabel,
            symbol: connectionConfirmed
              ? "checkmark.circle.fill" : "exclamationmark.circle.fill",
            color: connectionConfirmed ? .green : .orange,
            isLoading: credentialChecking
              || (selected == "oauth" && model.providerDiscoveryInProgress)
              || model.busy.contains(selected))
          GatewayStatusCard(
            title: selected == "oauth" ? "ChatGPTログイン" : "APIキー", value: authenticationLabel,
            symbol: authenticationConfirmed
              ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.questionmark",
            color: authenticationConfirmed ? .green : .orange,
            isLoading: credentialChecking || model.busy.contains(selected)
              || (selected == "oauth" && model.busy.contains("oauth.cancel")))
        }
        if credentialChecking {
          Text("認証情報を確認中です。キーチェーンの確認画面が表示されている場合は操作してください。")
            .font(.caption).foregroundStyle(.secondary)
        }
        if let error = model.credentialStatuses[selected]["error"].string {
          Text(error).foregroundStyle(.red)
          Button("認証を再試行") { model.refresh(selected) }
            .disabled(!model.serviceReady || model.busy.contains(selected))
        }
        if selected == "oauth" {
          if !model.account.isEmpty {
            Label(model.account, systemImage: "person.crop.circle")
              .font(.body.weight(.medium)).textSelection(.enabled)
          }
          HStack {
            Button("ChatGPTでログイン") { model.login() }
            Button("ログアウト") { model.logout() }
            if model.loginID != nil { Button("ログインをキャンセル") { model.cancelLogin() } }
          }
          .disabled(!model.serviceReady || (model.busy.contains("oauth") && model.loginID == nil))
        } else {
          SecureField("新しいAPIキー", text: $apiKey).disabled(!model.serviceReady)
          HStack {
            Button("キーを保存・置換") {
              model.saveKey(selected, key: apiKey)
              apiKey = ""
            }.disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("キーを削除") {
              model.saveKey(selected, key: "")
              apiKey = ""
            }
          }.disabled(!model.serviceReady || model.busy.contains(selected))
        }
        HStack {
          Button("接続確認・モデル一覧を更新") { model.refresh(selected) }
            .disabled(!model.serviceReady || model.busy.contains(selected))
          Button("使用可能モデル一覧…") {
            model.modelSettingsProvider = selected
            openWindow(id: "models")
          }
          .disabled(!model.canConfigureModels(for: selected))
        }
      }
      if selected == "oauth" {
        Section("メニューバーの使用量表示") {
          Toggle(
            "使用量を表示",
            isOn: Binding(
              get: { model.usageDisplaySettings.enabled },
              set: { enabled in
                var value = model.usageDisplaySettings
                value.enabled = enabled
                model.saveUsageDisplay(value)
              }))
          Picker(
            "更新間隔（分）",
            selection: Binding(
              get: { model.usageDisplaySettings.intervalMinutes },
              set: { minutes in
                var value = model.usageDisplaySettings
                value.intervalMinutes = minutes
                model.saveUsageDisplay(value)
              })
          ) {
            ForEach(UsageDisplaySettings.intervals, id: \.self) { Text("\($0)").tag($0) }
          }
          Text(
            "ChatGPT接続中にCodex利用枠の残量を表示します。有効な間はログイン後も自動で表示し、Consoleを終了しても動作します。オフにすると表示アプリも終了します。再表示するには、この設定をオンにしてください。"
          )
          .font(.caption).foregroundStyle(.secondary)
          if let error = model.usageDisplayError { Text(error).foregroundStyle(.red) }
        }.disabled(!model.serviceReady || !model.usageDisplayLoaded || model.usageDisplaySaving)
        Section("Codex CLI実行ファイル") {
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Text("適用中のパス").font(.headline)
              Spacer()
              Text(model.codexPathAutomatic ? "自動検出" : "手動指定")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
            }
            Text(codexPathLabel)
              .font(.system(.body, design: .monospaced))
              .foregroundStyle(model.codexResolvedPath != nil ? Color.primary : Color.secondary)
              .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if model.serviceReady && model.codexResolvedPath == nil {
              Label(
                "実行可能なCodex CLIが見つかりません。パスを指定して保存してください。",
                systemImage: "exclamationmark.triangle.fill"
              )
              .foregroundStyle(.orange)
            }
          }.padding(.vertical, 4)
          HStack {
            TextField("手動指定するパス（空欄は自動検出）", text: $model.settings.codexPath)
            Button("選択…") {
              let panel = NSOpenPanel()
              panel.canChooseDirectories = false
              panel.allowsMultipleSelection = false
              if panel.runModal() == .OK, let url = panel.url {
                model.settings.codexPath = url.path
              }
            }
            Button("自動検出に戻す") { model.settings.codexPath = "" }
              .disabled(model.settings.codexPath.isEmpty)
          }.disabled(!model.serviceReady)
          if model.settings.codexPath != model.codexConfiguredPath {
            Label("変更したパスを自動保存して反映します。", systemImage: "pencil.circle")
              .foregroundStyle(.orange)
          }
          Text("Codex CLIを利用します。Gateway専用の保存先とKeychainで認証します。")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      Section("共有の既定設定") {
        Toggle("このProviderを有効にする", isOn: preference.enabled)
        Text("公開モデル: \(availableModels.count)件")
          .font(.caption).foregroundStyle(.secondary)
        GatewayModelPicker(models: availableModels, selection: modelPreference)
          .id(selected)
          .disabled(availableModels.isEmpty)
        Picker("既定推論レベル", selection: preference.reasoningEffort) {
          Text("自動").tag("")
          ForEach(efforts, id: \.self) { Text($0).tag($0) }
        }
        settingsSaveStatus
        Text("各アプリは公開したモデルだけを利用できます。モデルや推論レベルの指定は、共有の既定設定より優先されます。")
          .font(.caption).foregroundStyle(.secondary)
      }.disabled(!model.serviceReady)
    }
    .formStyle(.grouped)
    .textFieldStyle(.roundedBorder)
    .frame(minWidth: 650, minHeight: 700)
    .onAppear { model.reload() }
    .task { await model.observeUsageDisplay() }
    .onChange(of: selected) { _, _ in apiKey = "" }
  }
  @ViewBuilder
  private var settingsSaveStatus: some View {
    switch model.settingsSaveState {
    case .idle:
      Text("共有設定は変更すると自動保存されます。")
        .font(.caption).foregroundStyle(.secondary)
    case .waiting:
      Label("変更を自動保存します", systemImage: "clock")
        .foregroundStyle(.secondary)
    case .saving:
      HStack {
        Text("共有設定を自動保存中")
        ProgressView().controlSize(.mini).frame(width: 14, height: 14)
          .accessibilityLabel("共有設定を自動保存中")
      }
    case .saved:
      Label("共有設定は自動保存済み", systemImage: "checkmark.circle.fill")
        .foregroundStyle(.green)
    case .failed(let message):
      Label("設定の保存・反映を確認できませんでした。\(message)", systemImage: "exclamationmark.triangle.fill")
        .foregroundStyle(.red)
      Button("保存を再試行") { model.retrySettingsSave() }
    }
  }
  private var credentialChecking: Bool {
    model.serviceReady && model.credentialStatuses[selected]["state"].string == "checking"
  }
  private var connectionLabel: String {
    guard model.serviceReady else { return "サービス未接続" }
    if provider?.enabled == false { return "無効" }
    if credentialChecking || model.busy.contains(selected) { return "確認・処理中" }
    if provider?.connected == true { return "接続確認済み" }
    return selected == "oauth" && model.providerDiscoveryInProgress ? "接続確認中" : "未確認"
  }
  private var connectionConfirmed: Bool {
    model.serviceReady && provider?.connected == true && provider?.enabled == true
      && !model.busy.contains(selected)
  }
  private var authenticationConfirmed: Bool {
    model.serviceReady && provider?.configured == true
      && (selected != "oauth" || !model.busy.contains("oauth"))
  }
  private var authenticationLabel: String {
    guard model.serviceReady else { return "状態未確認" }
    if selected == "oauth" {
      if model.loginID != nil { return "ブラウザで認証待ち" }
      if model.busy.contains("oauth") { return "認証処理中" }
      return provider?.configured == true ? "ログイン済み" : "未ログイン"
    }
    switch model.credentialStatuses[selected]["state"].string {
    case "checking": return "認証情報を確認中"
    case "failed": return "認証情報の確認失敗"
    case "ready": return provider?.configured == true ? "保存済み" : "未設定"
    default: return "状態未確認"
    }
  }
  private var codexPathLabel: String {
    guard model.serviceReady else { return "サービスへの接続後に確認できます" }
    return model.codexResolvedPath
      ?? (model.codexConfiguredPath.isEmpty ? "検出されていません" : model.codexConfiguredPath)
  }
  private var availableModels: [GatewayModel] {
    return (provider?.models ?? []).filter {
      preference.wrappedValue.modelVisibility?[$0.id] != false
    }
  }
  private var efforts: [String] {
    let preferred = modelPreference.wrappedValue
    let automatic =
      availableModels.first { $0.id == provider?.defaultModel }
      ?? availableModels.first(where: \.isDefault) ?? availableModels.first
    let id = preferred.isEmpty ? automatic?.id : preferred
    return availableModels.first { $0.id == id }?.reasoningEfforts ?? []
  }
}

private struct GatewayStatusCard: View {
  let title: String
  let value: String
  let symbol: String
  let color: Color
  var isLoading = false

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: symbol).font(.title2).foregroundStyle(color)
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 6) {
          Text(title).font(.subheadline).foregroundStyle(.secondary)
          ZStack {
            if isLoading {
              ProgressView().controlSize(.mini)
                .accessibilityLabel("\(title)を更新中")
            }
          }
          .frame(width: 14, height: 14)
        }
        Text(value).font(.title3.weight(.semibold)).foregroundStyle(color)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    .accessibilityElement(children: .combine)
  }
}
