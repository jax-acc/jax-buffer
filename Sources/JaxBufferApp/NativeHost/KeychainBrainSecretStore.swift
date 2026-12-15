import Foundation
import os
import PetCore
import Security

/// Production macOS Keychain-backed secret store for AI Brain API keys.
/// Strictly stores keys in Keychain (`kSecClassGenericPassword`) under service
/// `top.jaxcn.jaxbuffer.brain.apikeys` — NEVER writes API keys to JSON settings,
/// UserDefaults, or diagnostic logs.
/// Caches per-profile key presence in memory so 1Hz telemetry polling never spams `securityd` XPC.
public final class KeychainBrainSecretStore: BrainSecretStore, Sendable {
  public let service: String
  private let presenceCache = OSAllocatedUnfairLock<[String: Bool]>(initialState: [:])

  public init(service: String = "top.jaxcn.jaxbuffer.brain.apikeys") {
    self.service = service
  }

  private func accountName(for profileId: String) -> String {
    "profile.\(profileId)"
  }

  public func loadKey(forProfileId profileId: String) -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: accountName(for: profileId),
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data,
          let value = String(data: data, encoding: .utf8) else {
      presenceCache.withLock { $0[profileId] = false }
      return nil
    }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let present = !trimmed.isEmpty
    presenceCache.withLock { $0[profileId] = present }
    return present ? trimmed : nil
  }

  @discardableResult
  public func saveKey(_ key: String, forProfileId profileId: String) -> Bool {
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      return deleteKey(forProfileId: profileId)
    }
    guard let data = trimmed.data(using: .utf8) else { return false }

    let baseQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: accountName(for: profileId),
    ]

    let updateAttrs: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
    ]

    let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
    if updateStatus == errSecSuccess {
      presenceCache.withLock { $0[profileId] = true }
      return true
    }

    var addQuery = baseQuery
    addQuery[kSecValueData as String] = data
    addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    addQuery[kSecAttrLabel as String] = "Jax Buffer AI Brain (\(profileId))"
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    if addStatus == errSecSuccess {
      presenceCache.withLock { $0[profileId] = true }
      return true
    }
    return false
  }

  @discardableResult
  public func deleteKey(forProfileId profileId: String) -> Bool {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: accountName(for: profileId),
    ]
    let status = SecItemDelete(query as CFDictionary)
    let ok = (status == errSecSuccess || status == errSecItemNotFound)
    if ok {
      presenceCache.withLock { $0[profileId] = false }
    }
    return ok
  }

  public func hasKey(forProfileId profileId: String) -> Bool {
    if let cached = presenceCache.withLock({ $0[profileId] }) {
      return cached
    }
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: accountName(for: profileId),
      kSecReturnAttributes as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let exists = (SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess)
    presenceCache.withLock { $0[profileId] = exists }
    return exists
  }
}
