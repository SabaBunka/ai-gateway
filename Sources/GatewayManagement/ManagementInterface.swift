import Darwin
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
    // launchdのargv[0]は相対パスになり得るため、OSから実際の実行ファイルを取得します。
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0 else {
      throw GatewayError("bundle_required", "Gatewayの実行ファイルの場所を取得できません。")
    }
    return try applicationURL(executable: URL(fileURLWithPath: String(cString: buffer)))
  }
  static func applicationURL(executable: URL) throws -> URL {
    var url = executable.resolvingSymlinksInPath().standardizedFileURL
    while url.path != "/" {
      if url.pathExtension == "app" { return url }
      url.deleteLastPathComponent()
    }
    throw GatewayError("bundle_required", "管理接続には署名済みのAI Gateway Console.appが必要です。")
  }
  public static func serviceApplicationURL() throws -> URL {
    let app = try applicationURL()
    guard app.lastPathComponent == "AIGatewayMenuBar.app" else { return app }
    let host = app.deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    guard host.pathExtension == "app" else {
      throw GatewayError("bundle_required", "同梱アプリから起動してください。")
    }
    return host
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
