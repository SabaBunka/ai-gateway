import Foundation
import GatewayConfiguration
import GatewayProtocol
import GatewayTransport

public actor GatewaySettingsStore {
  private let url: URL
  private var value: GatewaySettings
  private var display: UsageDisplaySettings?
  public init(url: URL = GatewayPaths.support.appendingPathComponent("settings.json")) throws {
    self.url = url
    if FileManager.default.fileExists(atPath: url.path) {
      self.value = try JSONDecoder().decode(GatewaySettings.self, from: Data(contentsOf: url))
    } else {
      self.value = GatewaySettings()
    }
  }
  public func usageDisplaySettings() throws -> UsageDisplaySettings {
    if let display { return display }
    let path = url.deletingLastPathComponent().appendingPathComponent("usage-display.json")
    guard FileManager.default.fileExists(atPath: path.path) else {
      let initial = UsageDisplaySettings()
      display = initial
      return initial
    }
    let settings = try JSONDecoder().decode(UsageDisplaySettings.self, from: Data(contentsOf: path))
    guard settings.isValid else { throw GatewayError.invalidParams }
    display = settings
    return settings
  }
  public func saveUsageDisplay(_ settings: UsageDisplaySettings) throws {
    guard settings.isValid else { throw GatewayError.invalidParams }
    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try GatewayPaths.validateDirectory(directory.path, create: false)
    let path = directory.appendingPathComponent("usage-display.json")
    try JSONEncoder().encode(settings).write(to: path, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    display = settings
  }
  public func usageDisplayFormat() throws -> String {
    let path = url.deletingLastPathComponent().appendingPathComponent("usage-display-format.txt")
    guard FileManager.default.fileExists(atPath: path.path) else {
      return UsageDisplayFormat.defaultValue
    }
    return try String(contentsOf: path, encoding: .utf8)
  }
  public func saveUsageDisplayFormat(_ format: String) throws {
    guard format.utf8.count <= 4096 else { throw GatewayError.invalidParams }
    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try GatewayPaths.validateDirectory(directory.path, create: false)
    let path = directory.appendingPathComponent("usage-display-format.txt")
    try Data(format.utf8).write(to: path, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
  }
  public func snapshot() -> GatewaySettings { value }
  public func save(_ settings: GatewaySettings) throws {
    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try GatewayPaths.validateDirectory(directory.path, create: false)
    let data = try JSONEncoder().encode(settings)
    try data.write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    value = settings
  }
}
