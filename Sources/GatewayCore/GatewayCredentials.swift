import Foundation
import GatewayProtocol
import Security

public protocol CredentialStorage: Sendable {
  func read(provider: String) throws -> String
  func save(provider: String, value: String) throws
}

public struct GatewayKeychain: CredentialStorage {
  public init() {}
  private func query(_ provider: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.ai-gateway.provider.\(provider)",
      kSecAttrAccount as String: "api-key",
    ]
  }
  public func read(provider: String) throws -> String {
    var query = query(provider)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var data: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &data)
    if status == errSecItemNotFound { return "" }
    guard status == errSecSuccess, let bytes = data as? Data,
      let result = String(data: bytes, encoding: .utf8)
    else { throw failure(status) }
    return result
  }
  public func save(provider: String, value: String) throws {
    let query = query(provider)
    if value.isEmpty {
      let status = SecItemDelete(query as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
      return
    }
    let attributes = [kSecValueData as String: Data(value.utf8)]
    var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      var item = query.merging(attributes) { _, new in new }
      item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      status = SecItemAdd(item as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw failure(status) }
  }
  private func failure(_ status: OSStatus) -> GatewayError {
    GatewayError("credentials_unavailable", "Keychainにアクセスできませんでした（\(status)）。Gatewayの権限を確認してください。")
  }
}

/// ProviderごとのKeychain I/Oキュー。生成やネットワーク待ちはこのキューへ入れません。
public final class ProviderCredentials: @unchecked Sendable {
  private let provider: String
  private let storage: any CredentialStorage
  private let queue: DispatchQueue
  private var cached: String?
  public init(provider: String, storage: any CredentialStorage) {
    self.provider = provider
    self.storage = storage
    self.queue = DispatchQueue(label: "com.ai-gateway.credentials.\(provider)")
  }
  func read() async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
      queue.async {
        do {
          let value = try self.cached ?? self.storage.read(provider: self.provider)
          self.cached = value
          continuation.resume(returning: value)
        } catch { continuation.resume(throwing: error) }
      }
    }
  }
  func save(_ input: String) async throws {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      queue.async {
        do {
          try self.storage.save(provider: self.provider, value: value)
          self.cached = value
          continuation.resume()
        } catch { continuation.resume(throwing: error) }
      }
    }
  }
}
