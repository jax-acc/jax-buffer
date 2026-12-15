import Foundation

public protocol ProfilePersistence: Sendable {
  func loadProfile() throws -> PetProfile?
  func saveProfile(_ profile: PetProfile) throws
  func appendEvent(_ event: DomainEvent) throws
  func loadEventIds() throws -> Set<UUID>
  func compactJournalIfNeeded(retainedIds: [UUID]) throws -> Bool
}

public extension ProfilePersistence {
  func compactJournalIfNeeded(retainedIds: [UUID]) throws -> Bool { false }
}

public final class InMemoryProfilePersistence: ProfilePersistence, @unchecked Sendable {
  private let lock = NSLock()
  private var profile: PetProfile?
  private var events: [DomainEvent] = []

  public init(initial: PetProfile? = nil) {
    self.profile = initial
  }

  public func loadProfile() throws -> PetProfile? {
    lock.lock(); defer { lock.unlock() }
    return profile
  }

  public func saveProfile(_ profile: PetProfile) throws {
    lock.lock(); defer { lock.unlock() }
    self.profile = profile
  }

  public func appendEvent(_ event: DomainEvent) throws {
    lock.lock(); defer { lock.unlock() }
    events.append(event)
  }

  public func loadEventIds() throws -> Set<UUID> {
    lock.lock(); defer { lock.unlock() }
    return Set(events.map(\.eventId))
  }

  public var recordedEvents: [DomainEvent] {
    lock.lock(); defer { lock.unlock() }
    return events
  }
}

/// Atomic JSON profile snapshot + bounded JSONL event journal with automatic `.bak`
/// corruption recovery and log compaction so startup stays O(1) across years of use.
public final class FileProfilePersistence: ProfilePersistence, Sendable {
  public let directoryURL: URL
  public let maxJournalLinesBeforeCompaction: Int
  public let maxRetainedIdempotencyIds: Int

  public var profileURL: URL { directoryURL.appendingPathComponent("pet_profile_v2.json") }
  public var eventLogURL: URL { directoryURL.appendingPathComponent("pet_events_v2.jsonl") }
  public var compactedIdsURL: URL { directoryURL.appendingPathComponent("pet_applied_ids_v2.json") }

  public init(
    directoryURL: URL,
    maxJournalLinesBeforeCompaction: Int = 500,
    maxRetainedIdempotencyIds: Int = 1000
  ) {
    self.directoryURL = directoryURL
    self.maxJournalLinesBeforeCompaction = max(4, maxJournalLinesBeforeCompaction)
    self.maxRetainedIdempotencyIds = max(16, maxRetainedIdempotencyIds)
  }

  public func loadProfile() throws -> PetProfile? {
    let fm = FileManager.default
    guard fm.fileExists(atPath: profileURL.path) else { return nil }
    do {
      let data = try Data(contentsOf: profileURL)
      return try JSONDecoder().decode(PetProfile.self, from: data)
    } catch {
      let backup = directoryURL.appendingPathComponent("pet_profile_v2.corrupt.\(CoreClock.nowMs()).bak")
      try? fm.moveItem(at: profileURL, to: backup)
      throw error
    }
  }

  public func saveProfile(_ profile: PetProfile) throws {
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(profile)
    try data.write(to: profileURL, options: .atomic)
  }

  public func appendEvent(_ event: DomainEvent) throws {
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    var line = try encoder.encode(event)
    line.append(0x0A)

    if FileManager.default.fileExists(atPath: eventLogURL.path) {
      let handle = try FileHandle(forWritingTo: eventLogURL)
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: line)
    } else {
      try line.write(to: eventLogURL, options: .atomic)
    }
  }

  public func loadEventIds() throws -> Set<UUID> {
    let fm = FileManager.default
    var ids: Set<UUID> = []

    if fm.fileExists(atPath: compactedIdsURL.path),
       let data = try? Data(contentsOf: compactedIdsURL),
       let saved = try? JSONDecoder().decode([UUID].self, from: data) {
      ids.formUnion(saved)
    }

    if fm.fileExists(atPath: eventLogURL.path),
       let raw = try? String(contentsOf: eventLogURL, encoding: .utf8) {
      let decoder = JSONDecoder()
      for line in raw.split(separator: "\n") where !line.isEmpty {
        if let data = line.data(using: .utf8),
           let event = try? decoder.decode(DomainEvent.self, from: data) {
          ids.insert(event.eventId)
        }
      }
    }
    return ids
  }

  public func compactJournalIfNeeded(retainedIds: [UUID]) throws -> Bool {
    let fm = FileManager.default
    guard fm.fileExists(atPath: eventLogURL.path) else { return false }
    let raw = try String(contentsOf: eventLogURL, encoding: .utf8)
    let lineCount = raw.split(separator: "\n", omittingEmptySubsequences: true).count
    guard lineCount >= maxJournalLinesBeforeCompaction else { return false }

    let trimmedIds = Array(retainedIds.suffix(maxRetainedIdempotencyIds))
    let data = try JSONEncoder().encode(trimmedIds)
    try data.write(to: compactedIdsURL, options: .atomic)
    try Data().write(to: eventLogURL, options: .atomic)
    return true
  }
}

public struct TransitionUnlockOutcome: Sendable, Equatable {
  public let transition: ProgressionTransition
  public let appliedEvent: DomainEvent
}

/// Authoritative L3 state owner applying idempotent domain events, reporting storage
/// diagnostics, and automatically evaluating data-driven progression transitions.
@MainActor
public final class PetStateStore {
  public private(set) var profile: PetProfile
  public var progressionGraph: ProgressionGraph
  public private(set) var diagnostics: [CoreDiagnostic] = []

  public var onDiagnostic: (@MainActor (CoreDiagnostic) -> Void)?
  public var onProgressionUnlocked: (@MainActor (TransitionUnlockOutcome) -> Void)?

  private let persistence: any ProfilePersistence
  private var appliedEventIds: Set<UUID>
  private var appliedEventOrder: [UUID]
  private var changeObservers: [UUID: @MainActor (PetProfile) -> Void] = [:]

  public init(
    persistence: any ProfilePersistence = InMemoryProfilePersistence(),
    progressionGraph: ProgressionGraph = ProgressionGraph(),
    defaultFormId: String? = nil
  ) {
    self.persistence = persistence
    self.progressionGraph = progressionGraph
    let loadedIds = (try? persistence.loadEventIds()) ?? []
    self.appliedEventIds = loadedIds
    self.appliedEventOrder = Array(loadedIds)

    do {
      if let loaded = try persistence.loadProfile() {
        self.profile = loaded
      } else {
        let initialForm = defaultFormId ?? progressionGraph.initialFormId
        self.profile = PetProfile(activeFormId: initialForm, unlockedFormIds: [initialForm])
        try persistence.saveProfile(self.profile)
      }
    } catch {
      let initialForm = defaultFormId ?? progressionGraph.initialFormId
      self.profile = PetProfile(activeFormId: initialForm, unlockedFormIds: [initialForm])
      recordDiagnostic(code: "profile_recovered_from_corrupt", message: error.localizedDescription)
      try? persistence.saveProfile(self.profile)
    }
  }

  @discardableResult
  public func observe(_ observer: @escaping @MainActor (PetProfile) -> Void) -> UUID {
    let token = UUID()
    changeObservers[token] = observer
    return token
  }

  public func removeObserver(_ token: UUID) {
    changeObservers.removeValue(forKey: token)
  }

  /// Applies a domain event idempotently and automatically evaluates progression graph
  /// transitions when `evaluateTransitions` is true (unified mutation pipeline).
  @discardableResult
  public func apply(
    _ event: DomainEvent,
    blackboard: [String: JSONValue] = [:],
    evaluateTransitions: Bool = true
  ) -> Bool {
    guard !appliedEventIds.contains(event.eventId) else { return false }
    appliedEventIds.insert(event.eventId)
    appliedEventOrder.append(event.eventId)
    PetProfileReducer.reduce(&profile, event: event)

    do {
      try persistence.appendEvent(event)
      try persistence.saveProfile(profile)
      if try persistence.compactJournalIfNeeded(retainedIds: appliedEventOrder) {
        recordDiagnostic(code: "journal_compacted", message: "Compacted domain event journal")
      }
    } catch {
      recordDiagnostic(code: "profile_persist_failed", message: error.localizedDescription)
    }

    for observer in changeObservers.values {
      observer(profile)
    }

    if evaluateTransitions && event.type != DomainEventType.formUnlock {
      let unlocks = evaluateProgression(blackboard: blackboard, timestampMs: event.timestampMs)
      for unlock in unlocks {
        onProgressionUnlocked?(unlock)
      }
    }
    return true
  }

  /// Evaluates progression graph transitions against the current profile & blackboard.
  public func evaluateProgression(
    blackboard: [String: JSONValue] = [:],
    timestampMs: Int64 = CoreClock.nowMs()
  ) -> [TransitionUnlockOutcome] {
    var outcomes: [TransitionUnlockOutcome] = []
    var guardLoop = 0
    while guardLoop < 16 {
      guardLoop += 1
      let eligible = progressionGraph.eligibleTransitions(for: profile, blackboard: blackboard)
      guard let first = eligible.first else { break }
      let unlockEvent = DomainEvent(
        type: DomainEventType.formUnlock,
        source: .localSystem,
        payload: [
          "formId": .string(first.toFormId),
          "activate": .bool(first.autoActivate),
          "transitionId": .string(first.id),
          "unlockEquipment": .object((first.unlockEquipment ?? [:]).mapValues(JSONValue.string)),
        ],
        timestampMs: timestampMs
      )
      if apply(unlockEvent, blackboard: blackboard, evaluateTransitions: false) {
        outcomes.append(TransitionUnlockOutcome(transition: first, appliedEvent: unlockEvent))
      } else {
        break
      }
    }
    return outcomes
  }

  private func recordDiagnostic(code: String, message: String) {
    let diag = CoreDiagnostic(code: code, message: message)
    diagnostics.append(diag)
    if diagnostics.count > 100 {
      diagnostics.removeFirst(diagnostics.count - 100)
    }
    onDiagnostic?(diag)
  }
}
