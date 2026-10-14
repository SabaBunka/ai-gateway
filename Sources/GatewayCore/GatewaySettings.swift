import Foundation
import GatewayConfiguration
import GatewayProtocol
import GatewayTransport

public actor GatewaySettingsStore {
  private let url: URL
  private var value: GatewaySettings
  public init(url: URL = GatewayPaths.support.appendingPathComponent("settings.json")) throws {
    self.url = url
    if FileManager.default.fileExists(atPath: url.path) {
      self.value = try JSONDecoder().decode(GatewaySettings.self, from: Data(contentsOf: url))
    } else {
      self.value = GatewaySettings()
    }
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
