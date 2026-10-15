import Foundation

public struct GatewayWebSource: Codable, Equatable, Sendable {
  public let url: String
  public let title: String

  public init(url: String, title: String) {
    self.url = url
    self.title = title
  }

  public var link: URL? {
    guard let value = URL(string: url),
      ["https", "http"].contains(value.scheme?.lowercased() ?? ""),
      let host = value.host, !host.isEmpty, value.user == nil, value.password == nil
    else { return nil }
    return value
  }
}

public struct GatewayCitation: Codable, Equatable, Sendable {
  public let sourceIndex: Int
  /// 確定した応答全体に対するUTF-16の範囲です。終端は含みません。
  public let startIndex: Int
  public let endIndex: Int

  public init(sourceIndex: Int, startIndex: Int, endIndex: Int) {
    self.sourceIndex = sourceIndex
    self.startIndex = startIndex
    self.endIndex = endIndex
  }
}

public struct GatewayWebSearchResult: Codable, Equatable, Sendable {
  public var sources: [GatewayWebSource]
  public var citations: [GatewayCitation]
  public var queries: [String]
  public var searchSuggestionsHTML: String?

  public init(
    sources: [GatewayWebSource] = [], citations: [GatewayCitation] = [],
    queries: [String] = [], searchSuggestionsHTML: String? = nil
  ) {
    self.sources = sources
    self.citations = citations
    self.queries = queries
    self.searchSuggestionsHTML = searchSuggestionsHTML
  }
}
