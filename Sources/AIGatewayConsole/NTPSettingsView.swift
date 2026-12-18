import GatewayConfiguration
import GatewayManagement
import SwiftUI

struct NTPSettingsView: View {
  @ObservedObject var model: GatewaySettingsModel
  @State private var input = ""
  @State private var status: NTPStatus?
  @State private var unavailable = false

  private var settings: NTPSettings { model.settings.ntp ?? NTPSettings() }
  private var address: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var valid: Bool {
    NTPSettings.address(address) != nil && !settings.allowedAddresses.contains(address)
  }

  var body: some View {
    Form {
      Section {
        Toggle(
          "NTPサーバーを有効にする",
          isOn: Binding(
            get: { settings.enabled },
            set: { enabled in update { $0.enabled = enabled } }))
        if !model.serviceReady || unavailable {
          Label("サービスに接続できません", systemImage: "exclamationmark.triangle")
        } else if let status {
          if let error = status.error {
            Text(error + (status.running ? "" : " 15秒ごとに再試行します。")).foregroundStyle(.red)
          } else {
            Label(status.running ? "稼働中" : "停止中", systemImage: "circle.fill")
              .foregroundStyle(status.running ? Color.green : Color.secondary)
          }
          LabeledContent("MacのIPv4アドレス") {
            Text(status.addresses.isEmpty ? "なし" : status.addresses.joined(separator: "\n"))
              .monospacedDigit().textSelection(.enabled)
          }
          LabeledContent("ポート", value: "UDP 123")
          LabeledContent(
            "最終応答", value: status.lastResponse?.formatted(date: .numeric, time: .standard) ?? "なし")
          LabeledContent("サービス起動後の応答回数", value: "\(status.responseCount) 回")
        } else {
          ProgressView()
        }
        if case .failed(let message) = model.settingsSaveState {
          Text(message).foregroundStyle(.red)
          Button("保存を再試行") { model.retrySettingsSave() }
        }
      }
      Section("接続を許可するIPv4アドレス") {
        ForEach(settings.allowedAddresses, id: \.self) { ip in
          HStack {
            Text(ip).monospacedDigit()
            Spacer()
            Button("削除") { update { $0.allowedAddresses.removeAll { $0 == ip } } }
          }
        }
        HStack {
          TextField("例 192.168.1.100", text: $input).onSubmit(add)
          Button("追加", action: add).disabled(!valid)
        }
        if !address.isEmpty && !valid {
          Text("未登録のIPv4アドレスを入力してください。").foregroundStyle(.red)
        }
        if settings.allowedAddresses.isEmpty {
          Text("アドレスを追加するまで待ち受けを開始しません。")
        }
      }
      Text("接続先には同じLAN上のMacのIPv4アドレスを指定してください。Macのスリープ中は応答できません。").font(.caption).foregroundStyle(
        .secondary)
    }
    .disabled(!model.serviceReady)
    .formStyle(.grouped)
    .frame(minWidth: 420, minHeight: 400)
    .task(id: model.serviceReady) {
      guard model.serviceReady else {
        status = nil
        return
      }
      while !Task.isCancelled {
        do {
          status = try await model.ntpStatus()
          unavailable = false
        } catch { unavailable = true }
        try? await Task.sleep(for: .seconds(2))
      }
    }
  }

  private func add() {
    guard valid else { return }
    update { $0.allowedAddresses.append(address) }
    input = ""
  }

  private func update(_ change: (inout NTPSettings) -> Void) {
    var value = settings
    change(&value)
    model.settings.ntp = value
  }
}
