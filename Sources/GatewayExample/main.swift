import Foundation
import GatewayClient
import GatewayProtocol

let client = GatewayClient(clientName: "swift-example")
do {
  var arguments = Array(CommandLine.arguments.dropFirst())
  let webSearch = arguments.first == "--web-search"
  if webSearch { arguments.removeFirst() }
  if arguments.isEmpty {
    let providers = try await client.providers()
    for provider in providers { print("\(provider.id): \(provider.connected ? "接続済み" : "未接続")") }
  } else {
    let provider = arguments[0]
    let input = arguments.dropFirst().joined(separator: " ")
    let response = try await client.generate(
      .init(
        provider: provider,
        messages: [.init(role: "user", text: input)], webSearch: webSearch)
    ) { event in
      if event.type == "text.delta", let text = event.text {
        FileHandle.standardOutput.write(Data(text.utf8))
      }
    }
    if let search = response.webSearch {
      for source in search.sources { print("\n\(source.title): \(source.url)") }
      // GUIではsearchSuggestionsHTMLもWebViewで表示してください。
    }
    print("\nmodel=\(response.model), tokens=\(response.usage?.total ?? 0)")
  }
  await client.disconnect()
} catch {
  FileHandle.standardError.write(Data((GatewayError.sanitized(error).message + "\n").utf8))
  exit(1)
}
