import Foundation

public struct RPCError: Codable, Equatable, Sendable {
  public let code: Int
  public let message: String
  public let data: GatewayError
  public init(_ error: GatewayError, code: Int = -32000) {
    self.code = code
    self.message = error.message
    self.data = error
  }
}

public struct RPCMessage: Codable, Sendable {
  public var jsonrpc = "2.0"
  public var id: String?
  public var method: String?
  public var params: JSONValue?
  public var result: JSONValue?
  public var error: RPCError?
  public init(
    id: String? = nil, method: String? = nil, params: JSONValue? = nil,
    result: JSONValue? = nil, error: RPCError? = nil
  ) {
    self.id = id
    self.method = method
    self.params = params
    self.result = result
    self.error = error
  }
}
