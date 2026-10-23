import AppKit
import GatewayConfiguration
import GatewayManagement
import GatewayProtocol

@MainActor
final class MenuBarDelegate: NSObject, NSApplicationDelegate {
  private let client = ManagementClient(menuBar: true)
  private var item: NSStatusItem?
  private var settings = UsageDisplaySettings()
  private let formatModel = UsageFormatModel()
  private var formatWindow: NSWindow?
  private var latestSnapshot: UsageDisplaySnapshot?
  private var polling: Task<Void, Never>?
  private var saving = false
  private var terminationSignal: DispatchSourceSignal?

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.mainMenu = makeMenuBarMainMenu()
    signal(SIGTERM, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    source.setEventHandler { NSApplication.shared.terminate(nil) }
    source.resume()
    terminationSignal = source
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
    formatModel.persist = { [client] text in
      _ = try await client.perform(
        "usageDisplay.format.save", params: .object(["format": .string(text)]))
    }
    formatModel.preview = { [weak self] text in
      guard let self, var snapshot = self.latestSnapshot else { return }
      snapshot.format = text
      self.render(snapshot)
    }
    polling = Task {
      while !Task.isCancelled {
        do {
          let revision = formatModel.revision
          let editing = formatModel.dirty
          var snapshot = try await client.usageDisplaySnapshot()
          guard snapshot.settings.enabled, snapshot.connected else {
            NSApplication.shared.terminate(nil)
            return
          }
          if !editing && revision == formatModel.revision { formatModel.accept(snapshot.format) }
          snapshot.format = formatModel.text
          latestSnapshot = snapshot
          settings = snapshot.settings
          render(snapshot)
        } catch {
          // サービスが停止したら表示アプリも終了します。再起動はサービスが判断します。
          NSApplication.shared.terminate(nil)
          return
        }
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
    }
  }
  @objc private func didWake() {
    Task { _ = try? await client.perform("usageDisplay.refresh") }
  }
  private func render(_ snapshot: UsageDisplaySnapshot) {
    if item == nil { item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) }
    let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    item?.button?.font = font
    item?.button?.attributedTitle = UsageStatusTitle.attributed(snapshot.title, font: font)
    item?.button?.toolTip =
      "Codex利用枠の残量"
      + (snapshot.updatedAt.map { "・更新: \($0.formatted(date: .omitted, time: .standard))" }
        ?? "・取得待ち") + (snapshot.failed ? "・更新に失敗しました" : "")
    item?.button?.target = self
    item?.button?.action = #selector(showMenu)
    item?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
  }
  @objc private func showMenu() {
    guard let item else { return }
    let menu = NSMenu()
    let intervals = NSMenu()
    for minutes in UsageDisplaySettings.intervals {
      let option = NSMenuItem(
        title: "\(minutes)", action: #selector(changeInterval(_:)), keyEquivalent: "")
      option.target = self
      option.tag = minutes
      option.state = settings.intervalMinutes == minutes ? .on : .off
      option.isEnabled = !saving
      intervals.addItem(option)
    }
    let interval = NSMenuItem(title: "更新間隔（分）", action: nil, keyEquivalent: "")
    interval.submenu = intervals
    menu.addItem(interval)
    let format = NSMenuItem(
      title: "表示書式を設定…", action: #selector(showFormatWindow), keyEquivalent: "")
    format.target = self
    menu.addItem(format)
    let console = NSMenuItem(
      title: "設定（AI-Gatewayコンソール）を開く", action: #selector(openConsole), keyEquivalent: "")
    console.target = self
    menu.addItem(console)
    menu.autoenablesItems = false
    intervals.autoenablesItems = false
    item.menu = menu
    item.button?.performClick(nil)
    item.menu = nil
  }
  @objc private func showFormatWindow() {
    if formatWindow == nil { formatWindow = makeUsageFormatWindow(model: formatModel) }
    NSApplication.shared.activate(ignoringOtherApps: true)
    formatWindow?.makeKeyAndOrderFront(nil)
  }
  @objc private func changeInterval(_ sender: NSMenuItem) {
    var value = settings
    value.intervalMinutes = sender.tag
    save(value)
  }
  @objc private func openConsole() {
    Task {
      do {
        let applicationURL = try GatewayCodeIdentity.serviceApplicationURL()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.openApplication(
          at: applicationURL, configuration: configuration)
      } catch {
        let alert = NSAlert()
        alert.messageText = "AI Gateway Consoleを開けませんでした"
        alert.informativeText = "同梱のConsoleアプリを確認して再試行してください。"
        alert.runModal()
      }
    }
  }
  private func save(_ value: UsageDisplaySettings) {
    guard !saving else { return }
    saving = true
    Task {
      defer { saving = false }
      do {
        _ = try await client.perform("usageDisplay.save", params: .encode(value))
        settings = value
      } catch {
        let alert = NSAlert()
        alert.messageText = "表示設定を保存できませんでした"
        alert.informativeText = "サービスへの接続を確認して再試行してください。"
        alert.runModal()
      }
    }
  }
}

@MainActor
func makeMenuBarMainMenu() -> NSMenu {
  let main = NSMenu()
  let application = NSMenu(title: "AI Gateway Usage")
  application.addItem(
    withTitle: "使用量ヘルパーを隠す", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
  main.addItem(withTitle: "AI Gateway Usage", action: nil, keyEquivalent: "").submenu = application
  let edit = NSMenu(title: "編集")
  // 標準アクションをレスポンダチェーンへ送り、入力欄と選択可能なTextで共有します。
  edit.addItem(withTitle: "切り取り", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
  edit.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
  edit.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
  edit.addItem(.separator())
  edit.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
  let item = NSMenuItem(title: "編集", action: nil, keyEquivalent: "")
  item.submenu = edit
  main.addItem(item)
  return main
}

@main
struct MenuBarApplication {
  @MainActor static func main() {
    guard let instance = try? MenuBarInstanceLock() else { return }
    let application = NSApplication.shared
    let delegate = MenuBarDelegate()
    application.delegate = delegate
    withExtendedLifetime((delegate, instance)) { application.run() }
  }
}
