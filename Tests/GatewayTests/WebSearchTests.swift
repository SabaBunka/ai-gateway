import Foundation
import GatewayProtocol
import XCTest

@testable import GatewayCore

actor GenerationUpdateLog {
  var values: [GenerationUpdate] = []
  func append(_ value: GenerationUpdate) { values.append(value) }
}

final class WebSearchTests: XCTestCase {
  func test検索は明示的に有効にした要求だけでツールを送る() throws {
    for kind in [APIProvider.Kind.openai, .gemini] {
      for enabled in [false, true] {
        let request = try APIProvider.generationRequest(
          kind: kind, key: "fixture", model: "model", effort: nil,
          request: .init(
            provider: kind.rawValue, messages: [.init(role: "user", text: "質問")], webSearch: enabled
          ))
        let body = try JSONDecoder().decode(JSONValue.self, from: request.httpBody!)
        if !enabled {
          XCTAssertEqual(body["tools"], .null)
        } else if kind == .openai {
          XCTAssertEqual(body["tools"].array?.first?["type"].string, "web_search")
          XCTAssertEqual(body["include"].array, ["web_search_call.action.sources"])
        } else {
          XCTAssertEqual(body["tools"].array?.first?["google_search"], .object([:]))
        }
      }
    }
  }

  func testOpenAIの検索状況と複数本文の引用範囲を変換する() async throws {
    let log = GenerationUpdateLog()
    let accumulator = APIResponseAccumulator(kind: .openai) { await log.append($0) }
    try await accumulator.receive(.object(["type": "response.web_search_call.in_progress"]))
    try await accumulator.receive(.object(["type": "response.output_text.delta", "delta": "途中"]))
    try await accumulator.receive(.object(["type": "response.web_search_call.completed"]))
    try await accumulator.receive(
      .object([
        "type": "response.completed",
        "response": .object([
          "status": "completed",
          "output": .array([
            .object([
              "type": "web_search_call",
              "action": .object([
                "query": "検索語",
                "sources": .array([
                  .object(["url": "https://example.com", "title": "公式資料"]),
                  .object(["url": "file:///private/secret", "title": "不正な出典"]),
                ]),
              ]),
            ]),
            .object([
              "type": "message",
              "content": .array([
                .object(["type": "output_text", "text": "前置き。"]),
                .object([
                  "type": "output_text", "text": "😀日本語。",
                  "annotations": .array([
                    .object([
                      "type": "url_citation", "url": "https://example.com", "title": "公式資料",
                      "start_index": .number(1), "end_index": .number(4),
                    ])
                  ]),
                ]),
              ]),
            ]),
          ]),
        ]),
      ]))
    let (text, _, search) = try await accumulator.completion()
    XCTAssertEqual(text, "前置き。😀日本語。")
    XCTAssertEqual(search?.sources.count, 1)
    XCTAssertEqual(search?.queries, ["検索語"])
    XCTAssertEqual(search?.citations, [.init(sourceIndex: 0, startIndex: 6, endIndex: 9)])
    let updates = await log.values
    XCTAssertEqual(updates, [.searchStarted, .textDelta("途中"), .searchCompleted])
  }

  func testGeminiのUTF8引用と検索候補を返し重複をまとめる() async throws {
    let log = GenerationUpdateLog()
    let accumulator = APIResponseAccumulator(kind: .gemini) { await log.append($0) }
    try await accumulator.receive(
      .object([
        "candidates": .array([
          .object(["content": .object(["parts": .array([.object(["text": "😀日本語。"])])])])
        ])
      ]))
    let metadata: JSONValue = .object([
      "webSearchQueries": .array(["検索語", "検索語"]),
      "searchEntryPoint": .object(["renderedContent": "<div>検索候補</div>"]),
      "groundingChunks": .array([
        .object(["web": .object(["uri": "https://example.com", "title": "公式資料"])]),
        .object(["web": .object(["uri": "javascript:alert(1)", "title": "不正"])]),
      ]),
      "groundingSupports": .array([
        .object([
          "segment": .object(["startIndex": .number(4), "endIndex": .number(13)]),
          "groundingChunkIndices": .array([.number(0), .number(1), .number(99)]),
        ]),
        .object([
          "segment": .object(["endIndex": .number(999)]),
          "groundingChunkIndices": .array([.number(0)]),
        ]),
      ]),
    ])
    for _ in 0..<2 {
      try await accumulator.receive(
        .object([
          "candidates": .array([
            .object(["finishReason": "STOP", "groundingMetadata": metadata])
          ])
        ]))
    }
    let (_, _, search) = try await accumulator.completion()
    XCTAssertEqual(search?.sources.count, 1)
    XCTAssertEqual(search?.citations, [.init(sourceIndex: 0, startIndex: 2, endIndex: 5)])
    XCTAssertEqual(search?.queries, ["検索語"])
    XCTAssertEqual(search?.searchSuggestionsHTML, "<div>検索候補</div>")
    let updates = await log.values
    XCTAssertEqual(updates, [.textDelta("😀日本語。"), .searchCompleted])
  }

  func test未検索と検索後の失敗を区別する() async throws {
    let accumulator = APIResponseAccumulator(kind: .openai) { _ in }
    try await accumulator.receive(.object(["type": "response.output_text.delta", "delta": "応答"]))
    try await accumulator.receive(
      .object(["type": "response.completed", "response": .object(["status": "completed"])]))
    let response = try await accumulator.completion()
    XCTAssertNil(response.2)
    let failed = APIResponseAccumulator(kind: .openai) { _ in }
    try await failed.receive(.object(["type": "response.web_search_call.in_progress"]))
    do {
      _ = try await failed.completion()
      XCTFail("未完了の検索結果を確定しないこと")
    } catch { XCTAssertEqual((error as? GatewayError)?.kind, "incomplete") }
  }
}
