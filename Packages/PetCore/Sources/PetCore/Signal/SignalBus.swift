import Foundation

/// Pluggable producer emitting normalized discrete `PetSignal` values and/or
/// updating continuous `ContextBlackboard` telemetry.
@MainActor
public protocol SignalProducer: AnyObject {
  var producerId: String { get }
  func start(emittingTo sink: @escaping @MainActor (PetSignal) -> Void, blackboard: any ContextBlackboard)
  func stop()
}

/// Reserved extension port for future local external integrations (CLI hooks,
/// MCP tool status feeds, Unix domain sockets, or localhost webhooks).
@MainActor
public protocol ExternalSignalIngest: SignalProducer {
  func ingestExternalPayload(_ data: Data) throws
}

@MainActor
public final class SignalBus {
  private var subscribers: [UUID: @MainActor (PetSignal) -> Void] = [:]
  private var producers: [String: any SignalProducer] = [:]
  private let blackboard: any ContextBlackboard
  private var isStarted = false

  public init(blackboard: any ContextBlackboard) {
    self.blackboard = blackboard
  }

  @discardableResult
  public func subscribe(_ handler: @escaping @MainActor (PetSignal) -> Void) -> UUID {
    let token = UUID()
    subscribers[token] = handler
    return token
  }

  public func unsubscribe(_ token: UUID) {
    subscribers.removeValue(forKey: token)
  }

  public func registerProducer(_ producer: any SignalProducer) {
    producers[producer.producerId] = producer
    if isStarted {
      producer.start(emittingTo: { [weak self] signal in
        self?.emit(signal)
      }, blackboard: blackboard)
    }
  }

  public func unregisterProducer(id: String) {
    if let existing = producers.removeValue(forKey: id) {
      existing.stop()
    }
  }

  public func startAllProducers() {
    guard !isStarted else { return }
    isStarted = true
    for producer in producers.values {
      producer.start(emittingTo: { [weak self] signal in
        self?.emit(signal)
      }, blackboard: blackboard)
    }
  }

  public func stopAllProducers() {
    guard isStarted else { return }
    isStarted = false
    for producer in producers.values {
      producer.stop()
    }
  }

  public func emit(_ signal: PetSignal) {
    let handlers = Array(subscribers.values)
    for handler in handlers {
      handler(signal)
    }
  }
}
