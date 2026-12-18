import Darwin
import Foundation

public struct NTPSettings: Codable, Equatable, Sendable {
  public var enabled = false
  public var allowedAddresses: [String] = []
  public init() {}

  public static func address(_ text: String) -> UInt32? {
    var address = in_addr()
    guard !text.utf8.contains(0), inet_pton(AF_INET, text, &address) == 1,
      (1...223).contains(UInt32(bigEndian: address.s_addr) >> 24)
    else { return nil }
    return address.s_addr
  }

  public var isValid: Bool {
    Set(allowedAddresses.compactMap(Self.address)).count == allowedAddresses.count
  }
}

public struct NTPStatus: Codable, Sendable {
  public var running = false
  public var error: String?
  public var addresses: [String] = []
  public var lastResponse: Date?
  public var responseCount = 0
  public init() {}
}
