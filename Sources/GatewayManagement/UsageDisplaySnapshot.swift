import Foundation
import GatewayConfiguration
import GatewayProtocol

public struct UsageDisplaySnapshot: Codable, Sendable {
  public var format = UsageDisplayFormat.defaultValue
  public var settings: UsageDisplaySettings
  public var connected: Bool
  public var fiveHourRemaining: Int?
  public var weeklyRemaining: Int?
  public var fiveHourResetAt: Date?
  public var weeklyResetAt: Date?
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
      let remaining: Int?
      if case .number(let used) = window["usedPercent"], used.isFinite {
        remaining = Int(max(0, min(100, 100 - used)).rounded(.down))
      } else {
        remaining = nil
      }
      let resetAt = window["resetsAt"].int.flatMap {
        $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil
      }
      switch window["windowDurationMins"].int {
      case 300:
        fiveHourRemaining = remaining
        fiveHourResetAt = resetAt
      case 10080:
        weeklyRemaining = remaining
        weeklyResetAt = resetAt
      default: break
      }
    }
  }
  public var title: String {
    let five = fiveHourRemaining.map { "\($0)%" } ?? "—"
    let week = weeklyRemaining.map { "\($0)%" } ?? "—"
    let rendered = format.replacingOccurrences(of: "{5h}", with: five)
      .replacingOccurrences(of: "{week}", with: week)
      .replacingOccurrences(
        of: "{5h-reset}", with: Self.resetTime(fiveHourResetAt, format: "HH:mm")
      )
      .replacingOccurrences(
        of: "{w-reset}", with: Self.resetTime(weeklyResetAt, format: "MM/dd HH:mm")
      )
      .replacingOccurrences(
        of: "{w-reset-date}", with: Self.resetTime(weeklyResetAt, format: "MM/dd")
      )
      .replacingOccurrences(of: "{warning}", with: failed ? " ⚠︎" : "")
      .replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "\r", with: " ")
    return rendered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "使用量" : rendered
  }

  private static func resetTime(_ date: Date?, format: String) -> String {
    guard let date else { return "—" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = .current
    formatter.dateFormat = format
    return formatter.string(from: date)
  }
}
