import Foundation
import GatewayConfiguration
import GatewayProtocol

public struct UsageDisplaySnapshot: Codable, Sendable {
  public var format = UsageDisplayFormat.defaultValue
  public var loginItemState: MenuBarLoginItemState = .off
  public var settings: UsageDisplaySettings
  public var connected: Bool
  public var fiveHourRemaining: Int?
  public var weeklyRemaining: Int?
  public var updatedAt: Date?
  public var failed: Bool
  public init(
    settings: UsageDisplaySettings, connected: Bool, limits: JSONValue = .null,
    updatedAt: Date? = nil, failed: Bool = false
  ) {
    self.settings = settings
    self.connected = connected
    self.updatedAt = updatedAt
    self.failed = failed
    let bucket = limits["rateLimitsByLimitId"]["codex"]
    for key in ["primary", "secondary"] {
      let window = bucket[key]
      guard case .number(let used) = window["usedPercent"], used.isFinite else { continue }
      let remaining = Int(max(0, min(100, 100 - used)).rounded(.down))
      switch window["windowDurationMins"].int {
      case 300: fiveHourRemaining = remaining
      case 10080: weeklyRemaining = remaining
      default: break
      }
    }
  }
  public var title: String {
    let five = fiveHourRemaining.map { "\($0)%" } ?? "—"
    let week = weeklyRemaining.map { "\($0)%" } ?? "—"
    let rendered = format.replacingOccurrences(of: "{5h}", with: five)
      .replacingOccurrences(of: "{week}", with: week)
      .replacingOccurrences(of: "{warning}", with: failed ? " ⚠︎" : "")
      .replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "\r", with: " ")
    return rendered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "使用量" : rendered
  }
}
