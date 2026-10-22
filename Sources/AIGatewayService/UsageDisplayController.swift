import Foundation
import GatewayConfiguration
import GatewayCore
import GatewayManagement
import GatewayProtocol

protocol UsageDisplayBackend: Sendable {
  func usageDisplaySettings() async throws -> UsageDisplaySettings
  func accountInfo() async -> JSONValue
  func readRateLimits() async throws -> JSONValue
}
extension LiveBackend: UsageDisplayBackend {}

/// 表示アプリの寿命と取得周期を管理し、生成処理とは独立して動作します。
actor UsageDisplayController {
  private let backend: any UsageDisplayBackend
  private let executable: URL?
  private var process: Process?
  private var termination: Task<Void, Never>?
  private var fetch: Task<Void, Never>?
  private var generation = UUID()
  private var limits: JSONValue = .null
  private var updatedAt: Date?
  private var failed = false
  private var nextFetch = Date.distantPast
  private var lastHelperContact = Date.distantPast
  private var nextLaunch = Date.distantPast
  private var previousSettings: UsageDisplaySettings?
  private var previousAccount: JSONValue = .null

  init(backend: any UsageDisplayBackend, executable: URL?) {
    self.backend = backend
    self.executable = executable
  }
  func snapshot() async throws -> UsageDisplaySnapshot {
    lastHelperContact = Date()
    let settings = try await backend.usageDisplaySettings()
    let account = await backend.accountInfo()
    let current = account == previousAccount && account != .null
    return UsageDisplaySnapshot(
      settings: settings, connected: account != .null, limits: current ? limits : .null,
      updatedAt: current ? updatedAt : nil, failed: current && failed)
  }
  func refreshAfterWake() { nextFetch = .distantPast }
  func run() async {
    while !Task.isCancelled {
      await reconcile()
      do { try await Task.sleep(for: .milliseconds(500)) } catch { break }
    }
    stop()
    await termination?.value
  }
  func reconcile() async {
    guard let settings = try? await backend.usageDisplaySettings() else {
      stop()
      return
    }
    let account = await backend.accountInfo()
    if previousAccount != account {
      resetFetch()
      previousAccount = account
    }
    if previousSettings != settings {
      nextFetch = .distantPast
      previousSettings = settings
    }
    guard settings.enabled, account != .null else {
      stop()
      return
    }
    if process?.isRunning != true, Date().timeIntervalSince(lastHelperContact) > 5,
      Date() >= nextLaunch, let executable
    {
      nextLaunch = Date().addingTimeInterval(5)
      let child = Process()
      child.executableURL = executable
      child.standardOutput = FileHandle.nullDevice
      child.standardError = FileHandle.nullDevice
      do {
        try child.run()
        process = child
        termination = nil
      } catch { failed = true }
    }
    guard fetch == nil, Date() >= nextFetch else { return }
    nextFetch = Date().addingTimeInterval(Double(settings.intervalMinutes * 60))
    let token = generation
    fetch = Task {
      do {
        let value = try await backend.readRateLimits()
        finish(value, token: token)
      } catch { finish(nil, token: token) }
    }
  }
  private func finish(_ value: JSONValue?, token: UUID) {
    guard token == generation else { return }
    fetch = nil
    failed = value == nil
    if let value {
      limits = value
      updatedAt = Date()
    }
  }
  private func resetFetch() {
    generation = UUID()
    fetch?.cancel()
    fetch = nil
    limits = .null
    updatedAt = nil
    failed = false
    nextFetch = .distantPast
  }
  func stop() {
    resetFetch()
    if let process, process.isRunning, termination == nil {
      process.terminate()
      termination = Task {
        try? await Task.sleep(for: .seconds(2))
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      }
    }
    // 終了が完了するまでは同じProcessを保持し、二重起動を防ぎます。
  }
}
