import GatewayConfiguration
import GatewayProtocol
import SwiftUI

struct GatewayModelSettingsView: View {
  @ObservedObject var model: GatewaySettingsModel

  private var providerID: String { model.modelSettingsProvider }
  private var provider: GatewayProvider? { model.providers.first { $0.id == providerID } }
  private var models: [GatewayModel] {
    (provider?.models ?? []).sorted {
      let order = $0.name.localizedStandardCompare($1.name)
      return order == .orderedSame
        ? $0.id.localizedStandardCompare($1.id) == .orderedAscending
        : order == .orderedAscending
    }
  }
  private var selectedCount: Int {
    models.filter { isEnabled($0.id) }.count
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(provider?.name ?? "使用可能モデル")
        .font(.title2.bold())
      Text("チェックがオンのモデルだけをクライアントへ公開します。初期状態はすべてオンです。変更はすぐに保存・反映されます。")
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("すべてチェックを入れる") {
          model.setModelsEnabled(models.map(\.id), enabled: true, provider: providerID)
        }
        Button("すべてチェックを外す") {
          model.setModelsEnabled(models.map(\.id), enabled: false, provider: providerID)
        }
        Spacer()
        Text("\(selectedCount) / \(models.count)件を公開")
          .foregroundStyle(.secondary)
      }
      .disabled(!model.canConfigureModels(for: providerID))
      List(models) { entry in
        Toggle(
          isOn: Binding(
            get: { isEnabled(entry.id) },
            set: { model.setModelsEnabled([entry.id], enabled: $0, provider: providerID) }
          )
        ) {
          VStack(alignment: .leading, spacing: 2) {
            Text(entry.name)
            if entry.name != entry.id {
              Text(entry.id).font(.caption).foregroundStyle(.secondary)
            }
          }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 3)
      }
      .disabled(!model.canConfigureModels(for: providerID))
      .overlay {
        if models.isEmpty {
          ContentUnavailableView(
            "モデル一覧を取得できません", systemImage: "list.bullet",
            description: Text("接続設定画面でProviderの接続状態を確認し、モデル一覧を更新してください。"))
        }
      }
      saveStatus
    }
    .padding(20)
    .frame(minWidth: 580, minHeight: 400)
  }

  private func isEnabled(_ id: String) -> Bool {
    model.settings.providers[providerID]?.modelVisibility?[id] != false
  }

  @ViewBuilder
  private var saveStatus: some View {
    switch model.settingsSaveState {
    case .idle, .saved:
      Text("チェックをすべて外すと、このProviderのモデルはクライアントで利用できなくなります。")
        .foregroundStyle(.secondary)
    case .waiting, .saving:
      Label("変更を反映中…", systemImage: "arrow.triangle.2.circlepath")
        .foregroundStyle(.secondary)
    case .failed(let message):
      Label(
        "保存・反映できませんでした。接続設定画面で再試行してください。\(message)", systemImage: "exclamationmark.triangle.fill"
      )
      .foregroundStyle(.red)
    }
  }
}
