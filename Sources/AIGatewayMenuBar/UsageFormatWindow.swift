import AppKit
import GatewayConfiguration
import SwiftUI

@MainActor
final class UsageFormatModel: ObservableObject {
  @Published private(set) var text = UsageDisplayFormat.defaultValue
  @Published private(set) var dirty = false
  @Published private(set) var error: String?
  private var editing = false
  private var saving = false
  private(set) var revision = 0
  var preview: ((String) -> Void)?
  var persist: ((String) async throws -> Void)?

  func accept(_ value: String) {
    guard !dirty, !editing, text != value else { return }
    text = value
  }
  func beginEditing() {
    editing = true
    revision += 1
  }
  func endEditing() {
    editing = false
    revision += 1
  }
  func receiveEditorText(_ value: String, hasMarkedText: Bool) {
    guard !hasMarkedText, value != text else { return }
    edit(value)
  }
  func edit(_ value: String) {
    text = value
    revision += 1
    dirty = true
    preview?(value)
    save()
  }
  func save() {
    guard !saving, dirty else { return }
    saving = true
    Task {
      defer { saving = false }
      while dirty {
        let version = revision
        let value = text
        guard value.utf8.count <= 4096 else {
          error = "書式はUTF-8で4096バイト以内にしてください。"
          return
        }
        do {
          guard let persist else { return }
          try await persist(value)
          error = nil
          // 保存中の追加入力を古い応答で上書きしません。
          if version == revision { dirty = false }
        } catch {
          self.error = "保存できませんでした。入力は保持されています。"
          return
        }
      }
    }
  }
}

/// モデルのリセットを入力欄へ反映し、日本語の変換中は書き戻しません。
struct UsageFormatTextField: NSViewRepresentable {
  @ObservedObject var model: UsageFormatModel

  func makeCoordinator() -> Coordinator { Coordinator(model: model) }
  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField(string: model.text)
    field.delegate = context.coordinator
    field.usesSingleLineMode = true
    field.lineBreakMode = .byClipping
    field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    field.setAccessibilityLabel("書式テキスト")
    return field
  }
  func updateNSView(_ field: NSTextField, context: Context) {
    if let editor = field.currentEditor() as? NSTextView {
      guard !editor.hasMarkedText(), editor.string != model.text else { return }
      editor.string = model.text
      editor.setSelectedRange(NSRange(location: (model.text as NSString).length, length: 0))
    }
    guard field.stringValue != model.text else { return }
    field.stringValue = model.text
  }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate {
    let model: UsageFormatModel
    init(model: UsageFormatModel) { self.model = model }
    func controlTextDidBeginEditing(_ notification: Notification) { model.beginEditing() }
    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      let editor = field.currentEditor() as? NSTextView
      model.receiveEditorText(
        editor?.string ?? field.stringValue, hasMarkedText: editor?.hasMarkedText() ?? false)
    }
    func controlTextDidEndEditing(_ notification: Notification) {
      if let field = notification.object as? NSTextField {
        model.receiveEditorText(field.stringValue, hasMarkedText: false)
      }
      model.endEditing()
    }
  }
}

struct UsageFormatView: View {
  @ObservedObject var model: UsageFormatModel
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("メニューバーの表示書式").font(.headline)
      UsageFormatTextField(model: model)
        .frame(height: 24)
      Text(
        "{5h}：5時間枠の残率（%付き）\n{week}：週間枠の残率（%付き）\n{5h-reset}：5時間枠のリセット時刻（15:30）\n{w-reset}：週間枠のリセット日時（10/26 09:00）\n{w-reset-date}：週間枠のリセット日（10/26）\n{sf:名前}：SF Symbols（例：{sf:clock}）\n{warning}：更新失敗時の警告印。それ以外は空文字"
      )
      Text(
        "時刻は端末のタイムゾーンで表示します。未取得の残率・リセット日時は「—」、改行は空白として表示します。未定義のパラメータや端末で利用できないシンボルはそのまま表示します。空欄の場合はメニューを開けるよう「使用量」と表示します。"
      )
      .font(.caption).foregroundStyle(.secondary)
      Text("アプリのデフォルト値").font(.headline)
      Text(UsageDisplayFormat.defaultValue)
        .font(.system(.body, design: .monospaced)).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
      Button("デフォルトにリセット") {
        NSApplication.shared.keyWindow?.makeFirstResponder(nil)
        model.edit(UsageDisplayFormat.defaultValue)
      }
      if let error = model.error {
        Text(error).foregroundStyle(.red)
        Button("保存を再試行") { model.save() }
      } else {
        Text(model.dirty ? "保存中…" : "変更は即座に反映・自動保存されます。")
          .font(.caption).foregroundStyle(.secondary)
      }
    }.padding(20).frame(width: 480)
  }
}

@MainActor
func makeUsageFormatWindow(model: UsageFormatModel) -> NSWindow {
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
    styleMask: [.titled, .closable], backing: .buffered, defer: false)
  window.title = "使用量の表示書式"
  window.contentView = NSHostingView(rootView: UsageFormatView(model: model))
  window.isReleasedWhenClosed = false
  window.center()
  return window
}
