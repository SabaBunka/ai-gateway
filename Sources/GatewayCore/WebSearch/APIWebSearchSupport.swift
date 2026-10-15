extension APIProvider {
  static func supportsWebSearch(kind: Kind, model: String) -> Bool? {
    let id = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
    if kind == .gemini {
      if ["embedding", "image", "tts", "live", "robotics"].contains(where: id.contains) {
        return false
      }
      if id.hasPrefix("gemini-2.") || id.hasPrefix("gemini-3.") { return true }
      if id.hasPrefix("gemini-1.") { return false }
    } else {
      if ["embedding", "audio", "realtime", "image", "transcribe", "tts", "search", "codex"]
        .contains(where: id.contains)
      {
        return false
      }
      if id.hasPrefix("gpt-4.1-nano") || id.hasPrefix("gpt-3.5") || id == "o1"
        || id.hasPrefix("o1-")
      {
        return false
      }
      if ["gpt-4.1", "gpt-5", "gpt-6", "o3", "o4-mini"].contains(where: id.hasPrefix) {
        return true
      }
    }
    // 一覧APIが検索対応を返さないモデルは、上流による検証に委ねます。
    return nil
  }
}
