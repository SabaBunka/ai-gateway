import Foundation
import GatewayProtocol
import Security

@objc public protocol ManagementInterface {
  func perform(_ method: String, payload: Data, reply: @escaping (Data) -> Void)
}

public struct ManagementReply: Codable, Sendable {
  public let result: JSONValue?
  public let error: GatewayError?
  public init(result: JSONValue? = nil, error: GatewayError? = nil) {
    self.result = result
    self.error = error
  }
}

public enum GatewayCodeIdentity {
  public static func applicationURL() throws -> URL {
    var url = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    while url.path != "/" {
      if url.pathExtension == "app" { return url }
      url.deleteLastPathComponent()
    }
    throw GatewayError("bundle_required", "管理接続には署名済みのAI Gateway.appが必要です。")
  }
  public static func requirement(for url: URL) throws -> String {
    var code: SecStaticCode?
    var requirement: SecRequirement?
    var text: CFString?
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
      let code, SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess,
      SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess,
      let requirement, SecRequirementCopyString(requirement, [], &text) == errSecSuccess,
      let text
    else { throw GatewayError("signature_required", "Gatewayのコード署名を検証できません。アプリをビルドし直してください。") }
    return text as String
  }
}
