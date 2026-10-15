import Foundation
import GatewayProtocol

struct WebSearchMetadata {
  private(set) var result = GatewayWebSearchResult()
  private(set) var searched = false

  mutating func markSearched() { searched = true }

  @discardableResult
  mutating func addSource(url: String?, title: String?) -> Int? {
    guard let url, url.utf8.count <= 8192 else { return nil }
    let source = GatewayWebSource(url: url, title: String((title ?? url).prefix(1024)))
    guard source.link != nil else { return nil }
    if let index = result.sources.firstIndex(where: { $0.url == url }) { return index }
    guard result.sources.count < 128 else { return nil }
    result.sources.append(source)
    return result.sources.count - 1
  }

  mutating func addCitation(source: Int?, range: Range<Int>?) {
    guard let source, let range, !range.isEmpty, result.citations.count < 512 else { return }
    let citation = GatewayCitation(
      sourceIndex: source, startIndex: range.lowerBound, endIndex: range.upperBound)
    if !result.citations.contains(citation) { result.citations.append(citation) }
  }

  mutating func addQueries(_ queries: [JSONValue]) {
    for query in queries.compactMap(\.string) where !query.isEmpty && result.queries.count < 32 {
      let value = String(query.prefix(2048))
      if !result.queries.contains(value) { result.queries.append(value) }
    }
  }

  mutating func readOpenAI(_ output: [JSONValue]) {
    var offset = 0
    for item in output {
      if item["type"].string == "web_search_call" {
        searched = true
        let action = item["action"]
        addQueries(action["queries"].array ?? [action["query"]])
        for source in action["sources"].array ?? [] {
          addSource(url: source["url"].string, title: source["title"].string)
        }
      }
      guard item["type"].string == "message" else { continue }
      for part in item["content"].array ?? [] where part["type"].string == "output_text" {
        let text = part["text"].string ?? ""
        for annotation in part["annotations"].array ?? []
        where annotation["type"].string == "url_citation" {
          searched = true
          let source = addSource(url: annotation["url"].string, title: annotation["title"].string)
          let range = Self.range(
            text: text, start: annotation["start_index"].int, end: annotation["end_index"].int,
            utf8: false
          ).map { ($0.lowerBound + offset)..<($0.upperBound + offset) }
          addCitation(source: source, range: range)
        }
        offset += text.utf16.count
      }
    }
  }

  mutating func readGemini(_ metadata: JSONValue, text: String) throws {
    guard metadata != .null else { return }
    let chunks = metadata["groundingChunks"].array ?? []
    let queries = metadata["webSearchQueries"].array ?? []
    let html = metadata["searchEntryPoint"]["renderedContent"].string
    guard !chunks.isEmpty || !queries.isEmpty || html != nil else { return }
    searched = true
    addQueries(queries)
    if let html {
      guard html.utf8.count <= 256 * 1024 else {
        throw GatewayError("response_too_large", "検索候補の表示データが上限に達しました。")
      }
      result.searchSuggestionsHTML = html
    }
    let indices = chunks.map {
      addSource(url: $0["web"]["uri"].string, title: $0["web"]["title"].string)
    }
    for support in metadata["groundingSupports"].array ?? [] {
      // Geminiの範囲はUTF-8のバイト位置なので、公開契約のUTF-16へ変換します。
      let range = Self.range(
        text: text, start: support["segment"]["startIndex"].int ?? 0,
        end: support["segment"]["endIndex"].int, utf8: true)
      for index in support["groundingChunkIndices"].array?.compactMap(\.int) ?? [] {
        guard indices.indices.contains(index) else { continue }
        addCitation(source: indices[index], range: range)
      }
    }
  }

  mutating func readCodex(_ item: JSONValue) {
    guard item["type"].string == "webSearch" else { return }
    searched = true
    addQueries(item["action"]["queries"].array ?? [item["action"]["query"], item["query"]])
    // app-serverの検索結果は不透明なJSONです。URLが明示された結果だけを公開します。
    for source in item["results"].array ?? [] {
      addSource(url: source["url"].string, title: source["title"].string)
    }
    addSource(url: item["action"]["url"].string, title: nil)
  }

  private static func range(text: String, start: Int?, end: Int?, utf8: Bool) -> Range<Int>? {
    guard let start, let end, start >= 0, end > start else { return nil }
    let lower: String.Index?
    let upper: String.Index?
    if utf8 {
      guard end <= text.utf8.count else { return nil }
      lower = String.Index(text.utf8.index(text.utf8.startIndex, offsetBy: start), within: text)
      upper = String.Index(text.utf8.index(text.utf8.startIndex, offsetBy: end), within: text)
    } else {
      guard end <= text.unicodeScalars.count else { return nil }
      lower = String.Index(
        text.unicodeScalars.index(text.unicodeScalars.startIndex, offsetBy: start), within: text)
      upper = String.Index(
        text.unicodeScalars.index(text.unicodeScalars.startIndex, offsetBy: end), within: text)
    }
    guard let lower, let upper else { return nil }
    return lower.utf16Offset(in: text)..<upper.utf16Offset(in: text)
  }
}
