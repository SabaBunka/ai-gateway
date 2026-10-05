import Foundation
import GatewayClient
import GatewayProtocol

let client = GatewayClient(clientName: "swift-example")
do {
  if CommandLine.arguments.count == 1 {
    let providers = try await client.providers()
    for provider in providers { print("\(provider.id): \(provider.connected ? "接続済み" : "未接続")") }
  } else {
    let provider = CommandLine.arguments[1]
    let input = CommandLine.arguments.dropFirst(2).joined(separator: " ")
    let response = try await client.generate(
      .init(
        provider: provider,
        messages: [.init(role: "user", text: input)])
    ) { event in
      if let text = event.text { FileHandle.standardOutput.write(Data(text.utf8)) }
    }
    print("\nmodel=\(response.model), tokens=\(response.usage?.total ?? 0)")
  }
  await client.disconnect()
} catch {
  FileHandle.standardError.write(Data((GatewayError.sanitized(error).message + "\n").utf8))
  exit(1)
}
