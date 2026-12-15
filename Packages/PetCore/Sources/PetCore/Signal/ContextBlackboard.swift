import Foundation

/// High-frequency continuous context store (pointer coordinates, typing cadence,
/// active app category, backlog counts, music tempo, focus lock).
/// Kept strictly separate from the discrete `SignalBus` to avoid event storms.
@MainActor
public protocol ContextBlackboard: AnyObject {
  func value(for key: String) -> JSONValue?
  func set(_ value: JSONValue?, for key: String)
  func snapshot() -> [String: JSONValue]
}

@MainActor
public final class InMemoryContextBlackboard: ContextBlackboard {
  private var storage: [String: JSONValue] = [:]
  private var observers: [UUID: (String, JSONValue?) -> Void] = [:]

  public init(initial: [String: JSONValue] = [:]) {
    self.storage = initial
  }

  public func value(for key: String) -> JSONValue? {
    storage[key]
  }

  public func set(_ value: JSONValue?, for key: String) {
    if storage[key] == value { return }
    storage[key] = value
    for observer in observers.values {
      observer(key, value)
    }
  }

  public func snapshot() -> [String: JSONValue] {
    storage
  }

  @discardableResult
  public func observe(_ handler: @escaping (String, JSONValue?) -> Void) -> UUID {
    let token = UUID()
    observers[token] = handler
    return token
  }

  public func removeObserver(_ token: UUID) {
    observers.removeValue(forKey: token)
  }
}
