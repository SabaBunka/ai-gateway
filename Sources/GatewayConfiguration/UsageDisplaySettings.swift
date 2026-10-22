public struct UsageDisplaySettings: Codable, Equatable, Sendable {
  public static let intervals = [1, 3, 5, 10, 20, 30, 60]
  public var enabled = false
  public var intervalMinutes = 1
  public init() {}
  public var isValid: Bool { Self.intervals.contains(intervalMinutes) }
}

public enum UsageDisplayFormat {
  public static let defaultValue = "5h 残{5h} / 週 残{week}{warning}"
}
