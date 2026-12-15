import Foundation
import Observation
import PetCore

public protocol SettingsPersistence: Sendable {
  func load() throws -> AppSettings?
  func save(_ settings: AppSettings) throws
}

public final class InMemorySettingsPersistence: SettingsPersistence, @unchecked Sendable {
  private let lock = NSLock()
  private var stored: AppSettings?

  public init(initial: AppSettings? = nil) {
    self.stored = initial
  }

  public func load() throws -> AppSettings? {
    lock.lock(); defer { lock.unlock() }
    return stored
  }

  public func save(_ settings: AppSettings) throws {
    lock.lock(); defer { lock.unlock() }
    stored = settings
  }
}

/// Atomic single-file settings storage with automatic `.corrupt.<ts>.bak` recovery.
public final class FileSettingsPersistence: SettingsPersistence, Sendable {
  public let fileURL: URL

  public init(fileURL: URL) {
    self.fileURL = fileURL
  }

  public static func defaultURL() -> URL {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    return appSupport
      .appendingPathComponent("top.jaxcn.buffer", isDirectory: true)
      .appendingPathComponent("settings_v2.json")
  }

  public func load() throws -> AppSettings? {
    let fm = FileManager.default
    guard fm.fileExists(atPath: fileURL.path) else { return nil }
    do {
      let data = try Data(contentsOf: fileURL)
      return try JSONDecoder().decode(AppSettings.self, from: data)
    } catch {
      let backup = fileURL.deletingLastPathComponent()
        .appendingPathComponent("settings_v2.corrupt.\(CoreClock.nowMs()).bak")
      try? fm.moveItem(at: fileURL, to: backup)
      throw error
    }
  }

  public func save(_ settings: AppSettings) throws {
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(settings)
    try data.write(to: fileURL, options: .atomic)
  }
}

/// Unified reactive Settings Center delivering 0ms live updates across PetCore,
/// BufferDomain, Audio, and Stage adapters.
@MainActor
@Observable
public final class SettingsStore {
  public var settings: AppSettings {
    didSet {
      guard !isApplyingInternal && settings != oldValue else { return }
      persistAndNotify()
    }
  }
  public private(set) var diagnostics: [CoreDiagnostic] = []

  private let persistence: any SettingsPersistence
  private var observers: [UUID: @MainActor (AppSettings) -> Void] = [:]
  private var isApplyingInternal = false

  public init(persistence: any SettingsPersistence = InMemorySettingsPersistence()) {
    self.persistence = persistence
    do {
      if let loaded = try persistence.load() {
        self.settings = loaded
      } else {
        self.settings = AppSettings()
        try? persistence.save(self.settings)
      }
    } catch {
      self.settings = AppSettings()
      diagnostics.append(CoreDiagnostic(
        code: "settings_recovered_from_corrupt",
        message: error.localizedDescription
      ))
      try? persistence.save(self.settings)
    }
  }

  @discardableResult
  public func observe(_ handler: @escaping @MainActor (AppSettings) -> Void) -> UUID {
    let token = UUID()
    observers[token] = handler
    handler(settings)
    return token
  }

  public func removeObserver(_ token: UUID) {
    observers.removeValue(forKey: token)
  }

  public func update(_ mutate: (inout AppSettings) -> Void) {
    var next = settings
    mutate(&next)
    guard next != settings else { return }
    isApplyingInternal = true
    settings = next
    isApplyingInternal = false
    persistAndNotify()
  }

  public func resetToDefaults() {
    update { $0 = AppSettings() }
  }

  public func isModuleEnabled(_ moduleId: String) -> Bool {
    settings.enabledModules.contains(moduleId)
  }

  public func setModuleEnabled(_ moduleId: String, enabled: Bool) {
    update { s in
      if enabled {
        s.enabledModules.insert(moduleId)
      } else {
        s.enabledModules.remove(moduleId)
      }
    }
  }

  public func moduleValue(moduleId: String, key: String) -> JSONValue? {
    settings.moduleSettings[moduleId]?[key]
  }

  public func setModuleValue(_ value: JSONValue?, moduleId: String, key: String) {
    update { s in
      var bucket = s.moduleSettings[moduleId] ?? [:]
      bucket[key] = value
      if bucket.isEmpty {
        s.moduleSettings.removeValue(forKey: moduleId)
      } else {
        s.moduleSettings[moduleId] = bucket
      }
    }
  }

  public func decodeModuleSettings<T: Decodable>(_ type: T.Type, moduleId: String) -> T? {
    guard let bucket = settings.moduleSettings[moduleId], !bucket.isEmpty else { return nil }
    guard let data = try? JSONEncoder().encode(bucket) else { return nil }
    return try? JSONDecoder().decode(T.self, from: data)
  }

  public func encodeModuleSettings<T: Encodable>(_ value: T, moduleId: String) {
    guard let data = try? JSONEncoder().encode(value),
          let dict = try? JSONDecoder().decode([String: JSONValue].self, from: data) else {
      return
    }
    update { s in
      if dict.isEmpty {
        s.moduleSettings.removeValue(forKey: moduleId)
      } else {
        s.moduleSettings[moduleId] = dict
      }
    }
  }

  private func persistAndNotify() {
    do {
      try persistence.save(settings)
    } catch {
      diagnostics.append(CoreDiagnostic(
        code: "settings_persist_failed",
        message: error.localizedDescription
      ))
    }
    for handler in observers.values {
      handler(settings)
    }
  }
}
