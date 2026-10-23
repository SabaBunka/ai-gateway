import AppKit

/// 書式中のSF Symbolsを、文字の間に配置する画像へ変換します。
@MainActor
enum UsageStatusTitle {
  private static let symbolPattern = try? NSRegularExpression(pattern: #"\{sf:([^{}]+)\}"#)

  static func attributed(_ title: String, font: NSFont) -> NSAttributedString {
    let result = NSMutableAttributedString(string: title)
    if let symbolPattern {
      let source = title as NSString
      let matches = symbolPattern.matches(
        in: title, range: NSRange(location: 0, length: source.length))
      // 後ろから置き換え、未処理の範囲がずれないようにします。
      for match in matches.reversed() {
        let name = source.substring(with: match.range(at: 1))
        guard
          let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .regular))
        else { continue }
        image.isTemplate = true
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(
          x: 0, y: ((font.capHeight - image.size.height) / 2).rounded(),
          width: image.size.width, height: image.size.height)
        result.replaceCharacters(in: match.range, with: NSAttributedString(attachment: attachment))
      }
    }
    result.addAttributes(
      [.font: font, .foregroundColor: NSColor.labelColor],
      range: NSRange(location: 0, length: result.length))
    return result
  }
}
