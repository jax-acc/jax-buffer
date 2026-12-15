import Foundation

/// Pluggable transport boundary for future networked pet-to-pet interactions.
@MainActor
public protocol SocialTransport: AnyObject {
  var isConnected: Bool { get }
  func start(onReceive: @escaping @MainActor (SocialEnvelope) -> Void)
  func send(_ envelope: SocialEnvelope) async throws
  func stop()
}

public enum SocialTransportError: Error, Equatable, Sendable {
  case offlineModeEnabled
}

/// Default offline-only implementation guaranteeing zero network requests today.
@MainActor
public final class LocalOfflineTransport: SocialTransport {
  public private(set) var isConnected: Bool = false

  public init() {}

  public func start(onReceive: @escaping @MainActor (SocialEnvelope) -> Void) {
    isConnected = false
  }

  public func send(_ envelope: SocialEnvelope) async throws {
    throw SocialTransportError.offlineModeEnabled
  }

  public func stop() {
    isConnected = false
  }
}
