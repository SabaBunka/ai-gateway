import GatewayConfiguration
import GatewayProtocol

/// 公開一覧と生成で同じ選択条件を使い、未選択モデルへの直接指定も拒否します。
struct ProviderModelSelection {
  let models: [GatewayModel]
  let defaultModel: String?

  init(models: [GatewayModel], preference: ProviderPreferences) {
    self.models = models.filter { preference.modelVisibility?[$0.id] != false }
    let preferred = preference.model.nilIfEmpty
    defaultModel =
      self.models.first { $0.id == preferred }?.id
      ?? self.models.first(where: \.isDefault)?.id ?? self.models.first?.id
  }

  func resolve(_ requested: String?) throws -> String {
    guard let id = requested?.nilIfEmpty ?? defaultModel,
      models.contains(where: { $0.id == id })
    else {
      throw GatewayError("model_unavailable", "公開中のモデルがないか、指定したモデルを利用できません。Consoleのモデル設定を確認してください。")
    }
    return id
  }
}
