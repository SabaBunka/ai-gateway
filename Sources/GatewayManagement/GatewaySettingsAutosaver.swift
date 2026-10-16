import Foundation
import GatewayConfiguration
import GatewayProtocol

public enum GatewaySettingsSaveState: Equatable, Sendable {
  case idle
  case waiting
  case saving
  case saved
  case failed(String)
}

/// 最新の編集をまとめ、保存中の追加変更も順番に反映します。
@MainActor
public final class GatewaySettingsAutosaver {
  public private(set) var savedSettings: GatewaySettings?
  public private(set) var state = GatewaySettingsSaveState.idle
  public var onStateChange: ((GatewaySettingsSaveState) -> Void)?
  public var hasUnsavedChanges: Bool { desired != nil }
  private var desired: GatewaySettings?
  private var revision = 0
  private var worker: Task<Void, Never>?
  private var waiting: Task<Void, Never>?
  private var immediate = false
  private let delay: Duration
  private let persist: (GatewaySettings) async throws -> Void

  public init(
    delay: Duration = .milliseconds(400),
    persist: @escaping (GatewaySettings) async throws -> Void
  ) {
    self.delay = delay
    self.persist = persist
  }

  /// 編集・保存中は、状態取得の応答で入力を上書きしません。
  @discardableResult
  public func acceptRemote(_ value: GatewaySettings) -> Bool {
    guard desired == nil, worker == nil else { return false }
    savedSettings = value
    changeState(.saved)
    return true
  }

  public func schedule(_ value: GatewaySettings, immediately: Bool = false) {
    immediate = immediately
    waiting?.cancel()
    revision += 1
    desired = value
    changeState(.waiting)
    start()
  }

  public func retry() {
    guard desired != nil else { return }
    start()
  }

  public func flush() async -> Bool {
    if desired != nil { start() }
    await worker?.value
    return desired == nil
  }

  private func start() {
    guard worker == nil else { return }
    worker = Task { [weak self] in await self?.savePending() }
  }

  private func savePending() async {
    defer { worker = nil }
    while let value = desired {
      let token = revision
      if !immediate {
        let waiting = Task<Void, Never> { [delay] in try? await Task.sleep(for: delay) }
        self.waiting = waiting
        await waiting.value
        self.waiting = nil
      }
      guard token == revision else { continue }
      if value == savedSettings {
        desired = nil
        changeState(.saved)
        return
      }
      changeState(.saving)
      do {
        try await persist(value)
        savedSettings = value
      } catch {
        if token != revision { continue }
        changeState(.failed(GatewayError.sanitized(error).message))
        return
      }
      if token == revision {
        desired = nil
        changeState(.saved)
      }
    }
  }

  private func changeState(_ value: GatewaySettingsSaveState) {
    state = value
    onStateChange?(value)
  }
}
