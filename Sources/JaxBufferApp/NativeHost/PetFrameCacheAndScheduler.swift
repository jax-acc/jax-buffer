import CoreGraphics
import Dispatch
import Foundation
import os
import PetCore
import QuartzCore

/// Pixel identity only. Consumers that share these pixels still own separate playback requests.
struct FrameCacheKey: Hashable, Sendable {
  let assetIdentity: String
  let assetRevision: UInt64
  let decodeBucketPx: Int
  let frameIndex: Int
  let patchIdentity: String?

  init(assetIdentity: String, assetRevision: UInt64, decodeBucketPx: Int, frameIndex: Int, patchIdentity: String? = nil) {
    self.assetIdentity = assetIdentity
    self.assetRevision = assetRevision
    self.decodeBucketPx = decodeBucketPx
    self.frameIndex = frameIndex
    self.patchIdentity = patchIdentity
  }

  /// Upgrades are immediate. Downgrades need eight pixels of headroom at a screen/zoom boundary.
  static func decodeBucketPx(
    renderedSize: CGSize, backingScaleFactor: CGFloat, sourceMaxDimension: Int, previous: Int? = nil
  ) -> Int {
    let required = max(renderedSize.width, renderedSize.height) * backingScaleFactor
    let buckets = [384, 512, 768]
    let bucket = buckets.first { required <= CGFloat($0) } ?? 768
    let limit = max(1, sourceMaxDimension)
    if let previous, previous > bucket, previous <= limit,
       previous == min(limit, buckets.first(where: { $0 > bucket }) ?? bucket),
       required > CGFloat(bucket - 8) { return previous }
    return min(bucket, limit)
  }
}

enum FrameDecodePriority: Int, Sendable, Comparable {
  case speculative, hub, lookahead, nextSegment, handoff, current

  static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

  var queuePriority: Operation.QueuePriority {
    switch self {
    case .current: .veryHigh
    case .handoff: .high
    case .nextSegment: .normal
    case .lookahead: .low
    case .hub, .speculative: .veryLow
    }
  }
}

/// Only execution changes under injection. Reservation, publication and delivery are shared.
protocol FrameDecodeScheduling: Sendable {
  func schedule(priority: FrameDecodePriority, _ work: @escaping @Sendable () -> Void)
  func scheduleDecode(priority: FrameDecodePriority, _ work: @escaping @Sendable () -> Void) -> Operation?
}

extension FrameDecodeScheduling {
  func scheduleDecode(priority: FrameDecodePriority, _ work: @escaping @Sendable () -> Void) -> Operation? {
    schedule(priority: priority, work)
    return nil
  }
}

struct ConcurrentFrameDecodeScheduler: FrameDecodeScheduling {
  static let shared = Self()
  static let workerLimit = min(3, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))

  private static let pool: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "top.jaxcn.jaxbuffer.frame-decode"
    queue.maxConcurrentOperationCount = workerLimit
    queue.qualityOfService = .userInitiated
    return queue
  }()

  func schedule(priority: FrameDecodePriority, _ work: @escaping @Sendable () -> Void) {
    _ = scheduleDecode(priority: priority, work)
  }

  func scheduleDecode(priority: FrameDecodePriority, _ work: @escaping @Sendable () -> Void) -> Operation? {
    let operation = BlockOperation { autoreleasepool(invoking: work) }
    operation.queuePriority = priority.queuePriority
    if priority == .speculative { operation.qualityOfService = .background }
    Self.pool.addOperation(operation)
    return operation
  }
}

struct ImmediateFrameDecodeScheduler: FrameDecodeScheduling {
  func schedule(priority: FrameDecodePriority, _ work: @escaping @Sendable () -> Void) { work() }
}

/// One receipt per decode, shared by all consumers. A pending audio or overlay barrier
/// retains it until a real commit, or drops it on cancellation. No pixels are retained here.
final class FrameApplication: Sendable {
  private let applied = OSAllocatedUnfairLock(initialState: false)
  private let report: (@Sendable (Bool) -> Void)?
  init(report: (@Sendable (Bool) -> Void)? = nil) { self.report = report }
  func markApplied() { applied.withLock { $0 = true } }
  deinit { report?(applied.withLock { $0 }) }
}

/// Single process-wide macOS memory pressure broadcaster so multiple stage caches and the WebP
/// mapping pool observe one consistent, sequence-numbered timeline instead of racing independent sources.
final class SystemMemoryPressureMonitor: Sendable {
  static let shared = SystemMemoryPressureMonitor()

  struct PressureSnapshot: Sendable, Equatable {
    let sequence: UInt64
    let eventRaw: UInt

    var event: DispatchSource.MemoryPressureEvent {
      DispatchSource.MemoryPressureEvent(rawValue: eventRaw)
    }

    var level: Int {
      let ev = event
      if ev.contains(.critical) { return 2 }
      if ev.contains(.warning) { return 1 }
      return 0
    }
  }

  private struct MonitorState: Sendable {
    var current = PressureSnapshot(sequence: 0, eventRaw: DispatchSource.MemoryPressureEvent.normal.rawValue)
    var observers: [UUID: @Sendable (PressureSnapshot) -> Void] = [:]
  }

  private let lock = OSAllocatedUnfairLock(initialState: MonitorState())
  private let queue = DispatchQueue(label: "top.jaxcn.jaxbuffer.memory-pressure", qos: .utility)
  private let source: DispatchSourceMemoryPressure?

  private init(attachSystemSource: Bool = true) {
    if attachSystemSource {
      let src = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: queue)
      source = src
      src.setEventHandler { [weak self] in
        guard let self else { return }
        self.broadcast(src.data)
      }
      src.activate()
    } else {
      source = nil
    }
  }

  static func makeForTesting() -> SystemMemoryPressureMonitor {
    SystemMemoryPressureMonitor(attachSystemSource: false)
  }

  deinit { source?.cancel() }

  var currentPressureLevel: Int {
    lock.withLock { $0.current.level }
  }

  var isUnderPressure: Bool {
    currentPressureLevel > 0
  }

  func currentSnapshot() -> PressureSnapshot {
    lock.withLock { $0.current }
  }

  func register(id: UUID, notify: @escaping @Sendable (PressureSnapshot) -> Void) -> PressureSnapshot {
    lock.withLock { state in
      state.observers[id] = notify
      return state.current
    }
  }

  func unregister(id: UUID) {
    lock.withLock { _ = $0.observers.removeValue(forKey: id) }
  }

  func broadcast(_ event: DispatchSource.MemoryPressureEvent) {
    let normalized: DispatchSource.MemoryPressureEvent = event.contains(.critical)
      ? .critical : event.contains(.warning) ? .warning : .normal
    let normalizedRaw = normalized.rawValue
    if normalized != .normal {
      AnimatedWebPClip.releaseDormantMappings()
    }
    let (snapshot, callbacks) = lock.withLock { state -> (PressureSnapshot, [@Sendable (PressureSnapshot) -> Void]) in
      let nextSeq = state.current.sequence &+ 1
      let next = PressureSnapshot(sequence: nextSeq, eventRaw: normalizedRaw)
      state.current = next
      return (next, Array(state.observers.values))
    }
    for notify in callbacks {
      notify(snapshot)
    }
  }
}

/// One versioned owner for both ordinary and Hub frames. Never retain an NSImage mirror.
/// A cache publication does not authorize a visual commit. The host rechecks the returned
/// PlaybackFrameRequest against its PlaybackSessionStateMachine before touching the stage.
final class PetFrameCache: Sendable {
  typealias Completion = @MainActor @Sendable (CGImage?) -> Void
  static let defaultByteBudget = 48 * 1024 * 1024
  static let hubLimit = 15
  /// Lean per-scope lookahead runway preserved under routine macOS `.warning` memory pressure so
  /// 60fps playback keeps high display cache hit rates while shedding hub/speculative frames.
  static let warningLookaheadLimit = 4
  /// Maximum paired layers (body + animated overlay) permitted in a single `(scope, lookaheadSlot)`
  /// under `.warning` pressure so paired body+overlay playback stays balanced without starving other scopes.
  static let warningMaxLayersPerSlot = 2

  typealias DisplayCompletion = @MainActor @Sendable (CGImage?, FrameApplication) -> Void
  static let maximumJobs = 64

  enum RequestKind: Sendable {
    case display
    case prefetch
  }

  private struct Consumer: Sendable {
    let scope: UUID?
    let sequence: UInt64
    let first: Bool
    let apply: DisplayCompletion
  }

  private struct OwnerClaim: Sendable {
    var priority: FrameDecodePriority
    /// Monotonic scope-local playback position (`scopeStep + relativeOffset`).
    /// Cross-scope comparisons ALWAYS convert back to relative distance `max(1, slot - scopeStep[scope])`.
    var lookaheadSlot: Int
  }

  // nil denotes an independent (non-playback) consumer such as the Hub or a static plate.
  private typealias Owners = [UUID?: OwnerClaim]

  private struct Entry {
    let image: CGImage
    let cost: Int
    var owners: Owners
    var lastUse: UInt64
    var priority: FrameDecodePriority { owners.values.map(\.priority).max() ?? .speculative }
  }

  private struct Demand {
    let decode: @Sendable () -> CGImage?
    let origin: RequestKind
    var promotedToDisplay: Bool = false
    var owners: Owners
    var consumers: [Consumer]
    var cost: Int
    let token: UInt64
    var operation: Operation?
    var decoding = false
    var ready: CGImage?
    var priority: FrameDecodePriority { owners.values.map(\.priority).max() ?? .speculative }
  }

  private struct Job: Sendable {
    let generation: UInt64
    let token: UInt64
  }

  private enum Reservation {
    case hit(CGImage, UInt64)
    case start(Job)
    case joined(promotedFromPrefetch: Bool)
    case rejected
  }

  private enum Pressure: String, Sendable { case normal, warning, critical }

  private struct State: Sendable {
    var assetRevision: UInt64
    var formId: String
    let budget: Int
    var generation: UInt64 = 0
    var nextToken: UInt64 = 0
    var inFlight: [FrameCacheKey: UInt64] = [:]
    var demands: [FrameCacheKey: Demand] = [:]
    var images: [FrameCacheKey: Entry] = [:]
    // Cancelled running decodes still occupy budget until the worker returns.
    var retiring: [UInt64: Int] = [:]
    var held: [UUID: CGImage] = [:]
    var totalBytes = 0
    var clock: UInt64 = 0
    var pressure: Pressure = .normal
    var lastSystemPressureSequence: UInt64 = 0
    var pressureEpoch: UInt64 = 0
    var current: [UUID?: FrameCacheKey] = [:]
    var nextImplicitLookaheadSlot: [UUID?: Int] = [:]
    var scopeStep: [UUID?: Int] = [:]
    var scopeLastSequence: [UUID: UInt64] = [:]
    var onRecoveredToNormal: (@MainActor @Sendable () -> Void)?

    var effectiveBudget: Int {
      if pressure == .critical { return 0 }
      return pressure == .warning ? budget / 2 : budget
    }

    var hubCount: Int {
      images.values.count { $0.priority == .hub } + demands.values.count { $0.priority == .hub }
    }

    var lookaheadCount: Int {
      images.values.count { $0.priority == .lookahead } + demands.values.count { $0.priority == .lookahead }
    }

    /// Converts a scope-local monotonic `lookaheadSlot` back into cross-scope comparable
    /// logical distance (`1` = next frame, `2` = 2nd frame, ...) regardless of playback age.
    func relativeDistance(scope: UUID?, slot: Int) -> Int {
      max(1, slot - scopeStep[scope, default: 0])
    }

    /// Minimum relative playback distance across all scopes holding a `.lookahead` claim on an item.
    func urgentRelativeDistance(for owners: Owners) -> Int {
      var best = Int.max
      for (scope, claim) in owners where claim.priority == .lookahead {
        let distance = relativeDistance(scope: scope, slot: claim.lookaheadSlot)
        if distance < best { best = distance }
      }
      return best
    }

    /// Counts EVERY `.lookahead` claim belonging to `scope` (even if another scope currently owns the
    /// same pixel key at `.current` or `.handoff`), preventing cap breaches on owner demotion.
    func ownerLookaheadSlotCounts(for scope: UUID?, excludingKey: FrameCacheKey? = nil) -> [Int: Int] {
      var counts: [Int: Int] = [:]
      for (k, entry) in images where k != excludingKey {
        if let claim = entry.owners[scope], claim.priority == .lookahead {
          counts[claim.lookaheadSlot, default: 0] += 1
        }
      }
      for (k, demand) in demands where k != excludingKey {
        if let claim = demand.owners[scope], claim.priority == .lookahead {
          counts[claim.lookaheadSlot, default: 0] += 1
        }
      }
      return counts
    }

    func canAcceptWarningLookahead(scope: UUID?, slot: Int, excludingKey: FrameCacheKey? = nil) -> Bool {
      let counts = ownerLookaheadSlotCounts(for: scope, excludingKey: excludingKey)
      if let existingInSlot = counts[slot] {
        return existingInSlot < PetFrameCache.warningMaxLayersPerSlot
      }
      if counts.count < PetFrameCache.warningLookaheadLimit {
        return true
      }
      // Allow a closer imminent slot to displace a strictly further slot (enforceWarningLookaheadBounds trims the far end).
      if let furthest = counts.keys.max(), slot < furthest {
        return true
      }
      return false
    }

    /// Total bytes available across ALL scopes for `.lookahead` frames (cached + pending) after
    /// accounting for non-reclaimable non-lookahead pixels, demands, held display frames, and retiring work.
    func lookaheadPoolBudget() -> Int {
      let reclaimableImages = images.values.reduce(0) { total, entry in
        entry.priority <= .lookahead && !pinned(entry) ? total + entry.cost : total
      }
      let reclaimableDemands = demands.values.reduce(0) { total, demand in
        demand.priority <= .lookahead && demand.consumers.isEmpty ? total + demand.cost : total
      }
      return effectiveBudget - totalBytes - reservedBytes - uncachedHeldBytes + reclaimableImages + reclaimableDemands
    }

    /// Bytes currently held by OTHER scopes' `.lookahead` entries/demands at relative distance `<= distance`.
    /// Shared keys that `scope` itself also claims at `.lookahead` are counted in `scope`'s own footprint once.
    func protectedOtherScopeLookaheadBytes(upToDistance maxDistance: Int, excluding scope: UUID?) -> Int {
      var bytes = 0
      for entry in images.values where entry.priority == .lookahead && !pinned(entry) {
        if let scope, entry.owners[scope]?.priority == .lookahead { continue }
        if urgentRelativeDistance(for: entry.owners) <= maxDistance {
          bytes += entry.cost
        }
      }
      for demand in demands.values where demand.priority == .lookahead && demand.consumers.isEmpty {
        if let scope, demand.owners[scope]?.priority == .lookahead { continue }
        if urgentRelativeDistance(for: demand.owners) <= maxDistance {
          bytes += demand.cost
        }
      }
      return bytes
    }

    /// Existing `.lookahead` bytes belonging to `scope` grouped by relative distance so dual-layer
    /// (body + overlay) scopes budget against their actual per-slot cost.
    func ownLookaheadBytesByRelativeDistance(for scope: UUID) -> [Int: Int] {
      var byDist: [Int: Int] = [:]
      for entry in images.values where entry.priority == .lookahead && !pinned(entry) {
        if let claim = entry.owners[scope], claim.priority == .lookahead {
          let dist = relativeDistance(scope: scope, slot: claim.lookaheadSlot)
          byDist[dist, default: 0] += entry.cost
        }
      }
      for demand in demands.values where demand.priority == .lookahead && demand.consumers.isEmpty {
        if let claim = demand.owners[scope], claim.priority == .lookahead {
          let dist = relativeDistance(scope: scope, slot: claim.lookaheadSlot)
          byDist[dist, default: 0] += demand.cost
        }
      }
      return byDist
    }

    var reservedBytes: Int {
      demands.values.reduce(retiring.values.reduce(0, +)) { $0 + $1.cost }
    }

    /// Deduplicate by `CGImage` object identity so two scopes holding the same pixels are billed once.
    var heldBytes: Int {
      guard !held.isEmpty else { return 0 }
      var seen = Set<ObjectIdentifier>()
      return held.values.reduce(0) { total, image in
        seen.insert(ObjectIdentifier(image)).inserted ? total + image.bytesPerRow * image.height : total
      }
    }

    func pinned(_ entry: Entry) -> Bool {
      !held.isEmpty && held.values.contains { $0 === entry.image }
    }

    var uncachedHeldBytes: Int {
      guard !held.isEmpty else { return 0 }
      var seen = Set<ObjectIdentifier>()
      return held.values.reduce(0) { bytes, image in
        guard seen.insert(ObjectIdentifier(image)).inserted else { return bytes }
        return images.values.contains { $0.image === image } ? bytes : bytes + image.bytesPerRow * image.height
      }
    }

    /// Signed remaining budget without premature clamping so callers never mask an over-budget deficit.
    func signedAvailableBytes(for priority: FrameDecodePriority, relativeLookaheadDistance: Int? = nil) -> Int {
      let reclaimableImages = images.values.reduce(0) { total, entry in
        guard !pinned(entry) else { return total }
        if entry.priority < priority { return total + entry.cost }
        if priority == .lookahead, let targetRel = relativeLookaheadDistance,
           entry.priority == .lookahead, urgentRelativeDistance(for: entry.owners) > targetRel {
          return total + entry.cost
        }
        return total
      }
      let reclaimableDemands = demands.values.reduce(0) { total, demand in
        guard demand.consumers.isEmpty else { return total }
        if demand.priority < priority { return total + demand.cost }
        if priority == .lookahead, let targetRel = relativeLookaheadDistance,
           demand.priority == .lookahead, urgentRelativeDistance(for: demand.owners) > targetRel {
          return total + demand.cost
        }
        return total
      }
      return effectiveBudget - totalBytes - reservedBytes - uncachedHeldBytes + reclaimableImages + reclaimableDemands
    }

    func availableBytes(for priority: FrameDecodePriority, relativeLookaheadDistance: Int? = nil) -> Int {
      max(0, signedAvailableBytes(for: priority, relativeLookaheadDistance: relativeLookaheadDistance))
    }

    mutating func reset(assetRevision: UInt64, formId: String, evicted: inout [CGImage], cancelled: inout Int) {
      generation &+= 1
      self.assetRevision = assetRevision
      self.formId = formId
      for key in Array(demands.keys) { removeJob(key, evicted: &evicted, cancelled: &cancelled) }
      if !held.isEmpty {
        evicted.append(contentsOf: held.values)
        held.removeAll()
      }
      if !images.isEmpty {
        evicted.append(contentsOf: images.values.map(\.image))
        images.removeAll()
      }
      totalBytes = 0
      current.removeAll()
      nextImplicitLookaheadSlot.removeAll()
      scopeStep.removeAll()
      scopeLastSequence.removeAll()
    }

    mutating func touch(
      _ key: FrameCacheKey, priority: FrameDecodePriority, scope: UUID? = nil, lookaheadSlot: Int? = nil
    ) -> CGImage? {
      guard let entry = images[key] else { return nil }
      clock &+= 1
      images[key]?.lastUse = clock
      if priority > .speculative {
        let existing = entry.owners[scope]
        let nextPriority = max(priority, existing?.priority ?? .speculative)
        let nextSlot: Int
        if nextPriority == .lookahead {
          if let lookaheadSlot {
            nextSlot = lookaheadSlot
          } else if let existing, existing.priority == .lookahead {
            nextSlot = existing.lookaheadSlot
          } else {
            nextSlot = allocateImplicitSlot(for: scope)
          }
        } else {
          nextSlot = 0
        }
        images[key]?.owners[scope] = OwnerClaim(priority: nextPriority, lookaheadSlot: nextSlot)
      }
      return entry.image
    }

    mutating func allocateImplicitSlot(for scope: UUID?) -> Int {
      let next = nextImplicitLookaheadSlot[scope, default: 0] + 1
      nextImplicitLookaheadSlot[scope] = next
      return next
    }

    func owns(_ key: FrameCacheKey, _ job: Job) -> Bool {
      generation == job.generation && assetRevision == key.assetRevision && inFlight[key] == job.token
    }

    mutating func removeJob(_ key: FrameCacheKey, evicted: inout [CGImage], cancelled: inout Int) {
      guard let token = inFlight.removeValue(forKey: key), let demand = demands.removeValue(forKey: key) else { return }
      if demand.consumers.isEmpty { cancelled += 1 }
      if let ready = demand.ready { evicted.append(ready) }
      if demand.decoding { retiring[token] = demand.cost }
      demand.operation?.cancel()
    }

    mutating func withdraw(_ scope: UUID?, from key: FrameCacheKey, evicted: inout [CGImage], cancelled: inout Int) {
      guard var demand = demands[key], demand.owners.removeValue(forKey: scope) != nil else { return }
      if let scope {
        demand.consumers.removeAll { $0.scope == scope }
      }
      if demand.owners.isEmpty {
        removeJob(key, evicted: &evicted, cancelled: &cancelled)
      } else if demand.consumers.isEmpty && (pressure == .critical || (pressure == .warning && demand.priority <= .hub)) {
        removeJob(key, evicted: &evicted, cancelled: &cancelled)
      } else {
        demand.operation?.queuePriority = demand.priority.queuePriority
        demands[key] = demand
      }
    }

    /// Keep only the current lap's forward window. Unrelated consumers of the same
    /// pixels retain both their priority and their completion.
    mutating func slide(
      _ scope: UUID, keeping keys: Set<FrameCacheKey>, through sequence: UInt64,
      evicted: inout [CGImage], cancelled: inout Int
    ) {
      for (key, entry) in images where entry.owners[scope] != nil && !keys.contains(key) {
        images[key]?.owners[scope] = nil
      }
      for (key, demand) in demands where demand.owners[scope] != nil && !keys.contains(key) {
        if demand.consumers.contains(where: { $0.scope == scope && $0.sequence > sequence }) { continue }
        withdraw(scope, from: key, evicted: &evicted, cancelled: &cancelled)
      }
      if keys.isEmpty {
        nextImplicitLookaheadSlot[scope] = nil
        scopeStep[scope] = nil
        scopeLastSequence[scope] = nil
      } else {
        let prev = scopeLastSequence[scope] ?? 0
        if sequence != prev {
          scopeLastSequence[scope] = sequence
          scopeStep[scope, default: 0] += 1
        }
      }
    }

    mutating func pruneTransient(evicted: inout [CGImage], cancelled: inout Int) {
      for (key, demand) in demands where demand.priority <= .lookahead && demand.consumers.isEmpty {
        removeJob(key, evicted: &evicted, cancelled: &cancelled)
      }
      for (key, entry) in images where entry.priority <= .lookahead && !pinned(entry) {
        evict(key, evicted: &evicted)
      }
    }

    private enum EvictionVictim {
      case image(FrameCacheKey, priority: FrameDecodePriority, relativeDistance: Int, lastUse: UInt64)
      case demand(FrameCacheKey, priority: FrameDecodePriority, relativeDistance: Int, token: UInt64)

      var key: FrameCacheKey {
        switch self {
        case .image(let k, _, _, _), .demand(let k, _, _, _): return k
        }
      }

      var priority: FrameDecodePriority {
        switch self {
        case .image(_, let p, _, _), .demand(_, let p, _, _): return p
        }
      }

      var relativeDistance: Int {
        switch self {
        case .image(_, _, let d, _), .demand(_, _, let d, _): return d
        }
      }

      var isDemand: Bool {
        if case .demand = self { return true }
        return false
      }

      /// True if `self` should be evicted BEFORE `other`.
      /// 1. Lower priority ALWAYS goes first.
      /// 2. Equal `.lookahead`: LARGER cross-scope relative distance ALWAYS goes first across
      ///    BOTH `images` and `demands` (never discarding imminent frame 1 before frame 4 of any scope!).
      /// 3. Equal `.lookahead` and equal relative distance: queued demand before already-decoded image,
      ///    then newest token / newest lastUse.
      /// 4. Equal non-lookahead: consumerless demand before cached image, then oldest `lastUse` / newest `token`.
      func evictBefore(_ other: EvictionVictim) -> Bool {
        if priority != other.priority { return priority < other.priority }
        if priority == .lookahead {
          if relativeDistance != other.relativeDistance { return relativeDistance > other.relativeDistance }
          if isDemand != other.isDemand { return isDemand }
          switch (self, other) {
          case let (.image(_, _, _, a), .image(_, _, _, b)): return a > b
          case let (.demand(_, _, _, a), .demand(_, _, _, b)): return a > b
          default: return isDemand
          }
        }
        if isDemand != other.isDemand { return isDemand }
        switch (self, other) {
        case let (.image(_, _, _, a), .image(_, _, _, b)): return a < b
        case let (.demand(_, _, _, a), .demand(_, _, _, b)): return a > b
        default: return isDemand
        }
      }
    }

    private static func canDisplace(
      _ victim: EvictionVictim,
      forIncomingPriority incomingPriority: FrameDecodePriority,
      incomingRelativeDistance: Int
    ) -> Bool {
      if victim.priority < incomingPriority { return true }
      if incomingPriority == .lookahead, victim.priority == .lookahead {
        return victim.relativeDistance > incomingRelativeDistance
      }
      return false
    }

    private func nextVictim(
      allowDemands: Bool,
      excluding protectedKey: FrameCacheKey? = nil,
      predicate: ((EvictionVictim) -> Bool)? = nil
    ) -> EvictionVictim? {
      var best: EvictionVictim?
      for (key, entry) in images where key != protectedKey && !pinned(entry) {
        let candidate = EvictionVictim.image(
          key,
          priority: entry.priority,
          relativeDistance: urgentRelativeDistance(for: entry.owners),
          lastUse: entry.lastUse
        )
        if let predicate, !predicate(candidate) { continue }
        if best == nil || candidate.evictBefore(best!) { best = candidate }
      }
      if allowDemands {
        for (key, demand) in demands where key != protectedKey && demand.consumers.isEmpty {
          let candidate = EvictionVictim.demand(
            key,
            priority: demand.priority,
            relativeDistance: urgentRelativeDistance(for: demand.owners),
            token: demand.token
          )
          if let predicate, !predicate(candidate) { continue }
          if best == nil || candidate.evictBefore(best!) { best = candidate }
        }
      }
      return best
    }

    /// Enforces `.warning` per-scope lookahead bounds (at most `warningLookaheadLimit` distinct slots per scope
    /// and `warningMaxLayersPerSlot` layers per slot) across EVERY per-owner `.lookahead` claim (even when
    /// another scope temporarily holds the same key at `.current`/`.handoff`), evicting furthest-ahead slots
    /// across BOTH `images` and `demands` while leaving compliant windows untouched.
    mutating func enforceWarningLookaheadBounds(
      evicted: inout [CGImage], cancelled: inout Int, protecting protectedKey: FrameCacheKey? = nil
    ) {
      guard pressure == .warning else { return }
      for (key, demand) in demands where key != protectedKey && demand.priority <= .hub && demand.consumers.isEmpty {
        removeJob(key, evicted: &evicted, cancelled: &cancelled)
      }
      for (key, entry) in images where key != protectedKey && entry.priority <= .hub && !pinned(entry) {
        evict(key, evicted: &evicted)
      }
      var scopes = Set<UUID?>()
      for entry in images.values {
        for (scope, claim) in entry.owners where claim.priority == .lookahead { scopes.insert(scope) }
      }
      for demand in demands.values {
        for (scope, claim) in demand.owners where claim.priority == .lookahead { scopes.insert(scope) }
      }

      for scope in scopes {
        struct ScopedItem {
          let key: FrameCacheKey
          let slot: Int
          let isDemand: Bool
          let order: UInt64
        }
        var items: [ScopedItem] = []
        for (key, entry) in images {
          if let claim = entry.owners[scope], claim.priority == .lookahead {
            items.append(ScopedItem(key: key, slot: claim.lookaheadSlot, isDemand: false, order: entry.lastUse))
          }
        }
        for (key, demand) in demands {
          if let claim = demand.owners[scope], claim.priority == .lookahead {
            items.append(ScopedItem(key: key, slot: claim.lookaheadSlot, isDemand: true, order: demand.token))
          }
        }
        let sortedSlots = Set(items.map(\.slot)).sorted()
        let allowedSlots = Set(sortedSlots.prefix(PetFrameCache.warningLookaheadLimit))
        for item in items where !allowedSlots.contains(item.slot) {
          if item.isDemand {
            withdraw(scope, from: item.key, evicted: &evicted, cancelled: &cancelled)
          } else {
            images[item.key]?.owners[scope] = nil
            if let remaining = images[item.key], item.key != protectedKey,
               remaining.priority <= .hub && !pinned(remaining) {
              evict(item.key, evicted: &evicted)
            }
          }
        }
        for slot in allowedSlots {
          let inSlot = items.filter { $0.slot == slot }.sorted { lhs, rhs in
            if lhs.key == protectedKey { return false }
            if rhs.key == protectedKey { return true }
            if lhs.isDemand != rhs.isDemand { return lhs.isDemand }
            return lhs.order > rhs.order
          }
          if inSlot.count > PetFrameCache.warningMaxLayersPerSlot {
            for excess in inSlot.prefix(inSlot.count - PetFrameCache.warningMaxLayersPerSlot) {
              if excess.isDemand {
                withdraw(scope, from: excess.key, evicted: &evicted, cancelled: &cancelled)
              } else {
                images[excess.key]?.owners[scope] = nil
                if let remaining = images[excess.key], excess.key != protectedKey,
                   remaining.priority <= .hub && !pinned(remaining) {
                  evict(excess.key, evicted: &evicted)
                }
              }
            }
          }
        }
      }
    }

    mutating func evict(_ key: FrameCacheKey, evicted: inout [CGImage]) {
      if let entry = images.removeValue(forKey: key) {
        totalBytes -= entry.cost
        evicted.append(entry.image)
      }
    }

    /// Unified invariant & budget restoration invoked after EVERY state transition (`reserve`, `publish`,
    /// `holdForDisplay`, `updatePlaybackWindow`, `cancelPlayback`, decoded-cost reconciliation, and pressure).
    /// Always evaluates BOTH cached images and consumerless queued demands in one unified urgency order,
    /// protecting `protectedKey`, pinned held images, and demands with active display consumers.
    mutating func reconcile(
      evicted: inout [CGImage], cancelled: inout Int, protecting protectedKey: FrameCacheKey? = nil
    ) {
      if pressure == .warning {
        enforceWarningLookaheadBounds(evicted: &evicted, cancelled: &cancelled, protecting: protectedKey)
      } else if pressure == .critical {
        for (key, demand) in demands where key != protectedKey && demand.consumers.isEmpty {
          removeJob(key, evicted: &evicted, cancelled: &cancelled)
        }
        for (key, entry) in images where key != protectedKey && !pinned(entry) {
          evict(key, evicted: &evicted)
        }
      }
      while totalBytes + reservedBytes + uncachedHeldBytes > effectiveBudget {
        guard let victim = nextVictim(allowDemands: true, excluding: protectedKey) else { break }
        switch victim {
        case .image(let key, _, _, _):
          evict(key, evicted: &evicted)
        case .demand(let key, _, _, _):
          removeJob(key, evicted: &evicted, cancelled: &cancelled)
        }
      }
    }

    mutating func publish(
      _ key: FrameCacheKey, _ image: CGImage?, evicted: inout [CGImage], cancelled: inout Int
    ) -> [Consumer] {
      guard let demand = demands.removeValue(forKey: key) else { return [] }
      inFlight[key] = nil
      defer {
        reconcile(evicted: &evicted, cancelled: &cancelled, protecting: nil)
      }
      guard let image else { return demand.consumers }
      let cost = image.bytesPerRow * image.height
      guard cost > 0, cost <= effectiveBudget,
            pressure == .normal || (pressure == .warning && demand.priority >= .lookahead) else {
        return demand.consumers
      }
      clock &+= 1
      images[key] = Entry(image: image, cost: cost, owners: demand.owners, lastUse: clock)
      totalBytes += cost
      return demand.consumers
    }

    mutating func reserve(
      _ key: FrameCacheKey, priority: FrameDecodePriority, kind: RequestKind, hubFormId: String?,
      scope: UUID?, lookaheadSlot: Int?, decode: @escaping @Sendable () -> CGImage?, consumer: Consumer?,
      evicted: inout [CGImage], cancelled: inout Int
    ) -> Reservation {
      guard key.assetRevision == assetRevision, key.frameIndex >= 0, key.decodeBucketPx > 0,
            key.decodeBucketPx <= 16_777_216 else { return .rejected }
      if priority == .hub {
        guard hubFormId == formId, key.frameIndex == 0, pressure == .normal, hubCount < hubLimit else { return .rejected }
      }
      if priority <= .hub && pressure != .normal { return .rejected }
      if priority == .lookahead && pressure == .critical { return .rejected }

      if let scope, let consumer, priority == .current, consumer.sequence > 3 {
        // Leave room for slower decoders to make progress, but never build up an
        // unbounded tail of obsolete display requests (even for a repeating key).
        let oldest = consumer.sequence - 3
        for (candidate, demand) in demands where demand.owners[scope]?.priority == .current {
          if demand.consumers.contains(where: { $0.scope == scope && $0.sequence >= oldest }) {
            demands[candidate]?.consumers.removeAll { $0.scope == scope && $0.sequence < oldest }
          } else {
            withdraw(scope, from: candidate, evicted: &evicted, cancelled: &cancelled)
          }
        }
      }

      let resolvedSlot: Int
      let incomingRelativeDistance: Int
      if priority == .lookahead {
        let existingSlot = images[key]?.owners[scope]?.priority == .lookahead
          ? images[key]?.owners[scope]?.lookaheadSlot
          : (demands[key]?.owners[scope]?.priority == .lookahead ? demands[key]?.owners[scope]?.lookaheadSlot : nil)
        if let lookaheadSlot {
          resolvedSlot = scopeStep[scope, default: 0] + lookaheadSlot
        } else if let existingSlot {
          resolvedSlot = existingSlot
        } else {
          resolvedSlot = allocateImplicitSlot(for: scope)
        }
        incomingRelativeDistance = relativeDistance(scope: scope, slot: resolvedSlot)
        if pressure == .warning && !canAcceptWarningLookahead(scope: scope, slot: resolvedSlot, excludingKey: key) {
          reconcile(evicted: &evicted, cancelled: &cancelled)
          return .rejected
        }
      } else {
        resolvedSlot = 0
        incomingRelativeDistance = 0
      }

      func advanceCurrentOwnerIfNeeded() {
        guard priority == .current, key != current[scope] else { return }
        if let previous = current[scope], images[previous]?.owners[scope]?.priority == .current {
          images[previous]?.owners[scope] = nil
        }
        current[scope] = key
      }

      if let hit = touch(key, priority: priority, scope: scope, lookaheadSlot: priority == .lookahead ? resolvedSlot : nil) {
        advanceCurrentOwnerIfNeeded()
        reconcile(evicted: &evicted, cancelled: &cancelled, protecting: key)
        return .hit(hit, generation)
      }

      if var existing = demands[key] {
        advanceCurrentOwnerIfNeeded()
        let prevClaim = existing.owners[scope]
        let nextPriority = max(prevClaim?.priority ?? .speculative, priority)
        let nextSlot = (nextPriority == .lookahead) ? resolvedSlot : 0
        existing.owners[scope] = OwnerClaim(priority: nextPriority, lookaheadSlot: nextSlot)
        if let consumer { existing.consumers.append(consumer) }
        let promoted = (kind == .display && existing.origin == .prefetch && !existing.promotedToDisplay)
        if promoted { existing.promotedToDisplay = true }
        existing.operation?.queuePriority = existing.priority.queuePriority
        demands[key] = existing
        reconcile(evicted: &evicted, cancelled: &cancelled, protecting: key)
        return .joined(promotedFromPrefetch: promoted)
      }

      let estimate = key.decodeBucketPx * key.decodeBucketPx * 4
      let isCurrentDisplay = (priority == .current && kind == .display)
      let workingLimit = isCurrentDisplay ? budget : effectiveBudget

      // Calculate exact displaceable budget from strictly-less-urgent images AND consumerless demands
      // (including other scopes' strictly-further `.lookahead` frames!) before evicting anything.
      var displaceableImageBytes = 0
      var displaceableDemandBytes = 0
      var displaceableDemandCount = 0
      for (k, entry) in images where !pinned(entry) {
        let v = EvictionVictim.image(k, priority: entry.priority, relativeDistance: urgentRelativeDistance(for: entry.owners), lastUse: entry.lastUse)
        if Self.canDisplace(v, forIncomingPriority: priority, incomingRelativeDistance: incomingRelativeDistance) {
          displaceableImageBytes += entry.cost
        }
      }
      for (k, demand) in demands where demand.consumers.isEmpty {
        let v = EvictionVictim.demand(k, priority: demand.priority, relativeDistance: urgentRelativeDistance(for: demand.owners), token: demand.token)
        if Self.canDisplace(v, forIncomingPriority: priority, incomingRelativeDistance: incomingRelativeDistance) {
          displaceableDemandBytes += demand.cost
          displaceableDemandCount += 1
        }
      }

      // If `priority == .current`, advancing `current[scope]` will also demote the previous current image
      // of `scope` (if no other scope pins/holds it at >= .current), making it reclaimable on admission.
      let previousCurrentReclaimable: Int
      if priority == .current, let previous = current[scope], previous != key,
         let prevEntry = images[previous], !pinned(prevEntry), prevEntry.owners[scope]?.priority == .current {
        let remainingMax = prevEntry.owners.filter { $0.key != scope }.values.map(\.priority).max() ?? .speculative
        previousCurrentReclaimable = remainingMax < .current ? prevEntry.cost : 0
      } else {
        previousCurrentReclaimable = 0
      }

      let minJobs = (demands.count - displaceableDemandCount) + retiring.count
      let minReservedAndHeld = (reservedBytes - displaceableDemandBytes) + heldBytes + estimate
      let minTotalFootprint = (totalBytes - displaceableImageBytes - previousCurrentReclaimable)
        + (reservedBytes - displaceableDemandBytes) + uncachedHeldBytes + estimate

      guard minJobs < maximumJobs,
            minReservedAndHeld <= workingLimit,
            isCurrentDisplay || minTotalFootprint <= workingLimit else {
        reconcile(evicted: &evicted, cancelled: &cancelled)
        return .rejected
      }

      advanceCurrentOwnerIfNeeded()

      // Deterministically displace strictly-less-urgent victims in unified `nextVictim` order across
      // BOTH images and consumerless demands until budget and job limits are satisfied.
      while demands.count + retiring.count >= maximumJobs
        || reservedBytes + heldBytes + estimate > workingLimit
        || totalBytes + reservedBytes + uncachedHeldBytes + estimate > effectiveBudget {
        guard let victim = nextVictim(allowDemands: true, excluding: key, predicate: {
          Self.canDisplace($0, forIncomingPriority: priority, incomingRelativeDistance: incomingRelativeDistance)
        }) else { break }
        switch victim {
        case .image(let victimKey, _, _, _):
          evict(victimKey, evicted: &evicted)
        case .demand(let victimKey, _, _, _):
          removeJob(victimKey, evicted: &evicted, cancelled: &cancelled)
        }
      }

      nextToken &+= 1
      let token = nextToken
      inFlight[key] = token
      demands[key] = Demand(
        decode: decode,
        origin: kind,
        owners: [scope: OwnerClaim(priority: priority, lookaheadSlot: resolvedSlot)],
        consumers: consumer.map { [$0] } ?? [],
        cost: estimate,
        token: token
      )
      reconcile(evicted: &evicted, cancelled: &cancelled, protecting: key)
      return .start(Job(generation: generation, token: token))
    }
  }

  private let id = UUID()
  private let label: String
  private let state: OSAllocatedUnfairLock<State>
  private let scheduler: any FrameDecodeScheduling
  private let logger: PetPerfLogger
  private let pressureMonitor: SystemMemoryPressureMonitor?

  init(
    assetRevision: UInt64 = 0, formId: String = "", byteBudget: Int = defaultByteBudget,
    scheduler: any FrameDecodeScheduling = ConcurrentFrameDecodeScheduler.shared, logger: PetPerfLogger = .shared,
    label: String = "stage", subscribeToSystemPressure: Bool = true,
    pressureMonitor: SystemMemoryPressureMonitor = .shared
  ) {
    self.label = label
    self.logger = logger
    self.scheduler = scheduler
    self.pressureMonitor = subscribeToSystemPressure ? pressureMonitor : nil
    state = OSAllocatedUnfairLock(initialState: State(assetRevision: assetRevision, formId: formId, budget: max(0, byteBudget)))
    if subscribeToSystemPressure {
      let initial = pressureMonitor.register(id: id) { [weak self] snapshot in
        self?.handleSystemMemoryPressure(snapshot)
      }
      if initial.sequence > 0 {
        handleSystemMemoryPressure(initial)
      }
    }
  }

  deinit {
    pressureMonitor?.unregister(id: id)
    logger.unregisterMemoryPressureCache(id: id)
  }

  func setOnPressureRecoveredToNormal(_ handler: (@MainActor @Sendable () -> Void)?) {
    state.withLock { $0.onRecoveredToNormal = handler }
  }

  var totalBytes: Int { state.withLock { $0.totalBytes } }
  var inFlightCount: Int { state.withLock { $0.inFlight.count } }
  var hubCount: Int { state.withLock { $0.hubCount } }
  var currentPressureLabel: String { state.withLock { $0.pressure.rawValue } }

  func updateContext(assetRevision: UInt64, formId: String) {
    let result: ([CGImage], Int) = state.withLock { state in
      guard state.assetRevision != assetRevision || state.formId != formId else { return ([], 0) }
      var dropped: [CGImage] = []
      var cancelled = 0
      state.reset(assetRevision: assetRevision, formId: formId, evicted: &dropped, cancelled: &cancelled)
      return (dropped, cancelled)
    }
    if result.1 > 0 { logger.recordCacheEvent(prefetchCancelled: result.1) }
    _ = result.0
  }

  func clear() {
    let result: ([CGImage], Int) = state.withLock { state in
      var dropped: [CGImage] = []
      var cancelled = 0
      state.reset(assetRevision: state.assetRevision, formId: state.formId, evicted: &dropped, cancelled: &cancelled)
      return (dropped, cancelled)
    }
    if result.1 > 0 { logger.recordCacheEvent(prefetchCancelled: result.1) }
    _ = result.0
  }

  /// Cancelling one key does not change the generation. A replacement gets a different job token.
  func cancel(_ key: FrameCacheKey) {
    let result: ([CGImage], Int) = state.withLock { state in
      var dropped: [CGImage] = []
      var cancelled = 0
      state.removeJob(key, evicted: &dropped, cancelled: &cancelled)
      return (dropped, cancelled)
    }
    if result.1 > 0 { logger.recordCacheEvent(prefetchCancelled: result.1) }
    _ = result.0
  }

  var reservedBytes: Int { state.withLock { $0.reservedBytes } }
  var pendingDisplayBytes: Int { state.withLock { $0.heldBytes } }
  var waitingForMainBytes: Int { state.withLock { $0.demands.values.reduce(0) { $0 + ($1.ready == nil ? 0 : $1.cost) } } }

  func holdForDisplay(_ image: CGImage?, scope: UUID) {
    let result: ([CGImage], Int) = state.withLock { state in
      var dropped: [CGImage] = []
      var cancelled = 0
      if let previous = state.held[scope] { dropped.append(previous) }
      state.held[scope] = image
      state.reconcile(evicted: &dropped, cancelled: &cancelled)
      return (dropped, cancelled)
    }
    if result.1 > 0 { logger.recordCacheEvent(prefetchCancelled: result.1) }
    _ = result.0
  }

  func updatePlaybackWindow(scope: UUID, keeping keys: Set<FrameCacheKey>, through sequence: UInt64) {
    let result: ([CGImage], Int) = state.withLock { state in
      var dropped: [CGImage] = []
      var cancelled = 0
      state.slide(scope, keeping: keys, through: sequence, evicted: &dropped, cancelled: &cancelled)
      state.reconcile(evicted: &dropped, cancelled: &cancelled)
      return (dropped, cancelled)
    }
    if result.1 > 0 { logger.recordCacheEvent(prefetchCancelled: result.1) }
    _ = result.0
  }

  func cancelPlayback(scope: UUID) {
    let result: ([CGImage], Int) = state.withLock { state in
      var dropped: [CGImage] = []
      var cancelled = 0
      if let previous = state.held.removeValue(forKey: scope) { dropped.append(previous) }
      state.current[scope] = nil
      state.slide(scope, keeping: [], through: .max, evicted: &dropped, cancelled: &cancelled)
      state.reconcile(evicted: &dropped, cancelled: &cancelled)
      return (dropped, cancelled)
    }
    if result.1 > 0 { logger.recordCacheEvent(prefetchCancelled: result.1) }
    _ = result.0
  }

  func pruneTransientFrames() {
    let result: ([CGImage], Int) = state.withLock { state in
      var dropped: [CGImage] = []
      var cancelled = 0
      state.pruneTransient(evicted: &dropped, cancelled: &cancelled)
      return (dropped, cancelled)
    }
    if result.1 > 0 { logger.recordCacheEvent(prefetchCancelled: result.1) }
    _ = result.0
  }

  func handleSystemMemoryPressure(_ snapshot: SystemMemoryPressureMonitor.PressureSnapshot) {
    applyMemoryPressure(snapshot.event, systemSequence: snapshot.sequence, releaseDormantMappings: false)
  }

  func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
    applyMemoryPressure(event, systemSequence: nil, releaseDormantMappings: true)
  }

  private func applyMemoryPressure(
    _ event: DispatchSource.MemoryPressureEvent,
    systemSequence: UInt64?,
    releaseDormantMappings: Bool
  ) {
    let pressure: Pressure = event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal
    if releaseDormantMappings && pressure != .normal {
      AnimatedWebPClip.releaseDormantMappings()
    }
    let report: (
      applied: Bool,
      previous: Pressure,
      bytesBefore: Int, bytesAfter: Int,
      reservedBefore: Int, reservedAfter: Int,
      heldBytes: Int, effectiveBudget: Int,
      evicted: [CGImage], cancelled: Int,
      recoveryCallback: (@MainActor @Sendable () -> Void)?,
      recoveryEpoch: UInt64
    ) = state.withLock { state in
      if let seq = systemSequence {
        guard seq > state.lastSystemPressureSequence else {
          return (false, state.pressure, state.totalBytes, state.totalBytes, state.reservedBytes,
                  state.reservedBytes, state.heldBytes, state.effectiveBudget, [], 0, nil, state.pressureEpoch)
        }
        state.lastSystemPressureSequence = seq
      }
      let previous = state.pressure
      let bytesBefore = state.totalBytes
      let reservedBefore = state.reservedBytes
      state.pressure = pressure
      if previous != pressure {
        state.pressureEpoch &+= 1
      }
      let epoch = state.pressureEpoch
      var dropped: [CGImage] = []
      var cancelled = 0
      switch pressure {
      case .normal:
        break
      case .warning:
        state.reconcile(evicted: &dropped, cancelled: &cancelled)
      case .critical:
        for (key, demand) in state.demands where demand.consumers.isEmpty {
          state.removeJob(key, evicted: &dropped, cancelled: &cancelled)
        }
        dropped.append(contentsOf: state.images.values.map(\.image))
        state.images.removeAll()
        state.totalBytes = 0
        state.reconcile(evicted: &dropped, cancelled: &cancelled)
      }
      let recovery = (previous != .normal && pressure == .normal) ? state.onRecoveredToNormal : nil
      return (
        true, previous, bytesBefore, state.totalBytes, reservedBefore, state.reservedBytes,
        state.heldBytes, state.effectiveBudget, dropped, cancelled, recovery, epoch
      )
    }
    guard report.applied else { return }
    if report.cancelled > 0 { logger.recordCacheEvent(prefetchCancelled: report.cancelled) }
    let lookaheadCap: Int?
    switch pressure {
    case .normal: lookaheadCap = nil
    case .warning: lookaheadCap = Self.warningLookaheadLimit
    case .critical: lookaheadCap = 0
    }
    logger.recordMemoryPressure(
      cacheId: id,
      cacheLabel: label,
      from: report.previous.rawValue,
      to: pressure.rawValue,
      evictedCount: report.evicted.count,
      cancelledJobs: report.cancelled,
      bytesBefore: report.bytesBefore,
      bytesAfter: report.bytesAfter,
      reservedBefore: report.reservedBefore,
      reservedAfter: report.reservedAfter,
      heldBytes: report.heldBytes,
      effectiveBudget: report.effectiveBudget,
      lookaheadCap: lookaheadCap
    )
    if let recovery = report.recoveryCallback {
      let expectedEpoch = report.recoveryEpoch
      let runRecovery: @MainActor @Sendable () -> Void = { [weak self] in
        guard let self, self.state.withLock({ $0.pressureEpoch == expectedEpoch && $0.pressure == .normal }) else { return }
        recovery()
      }
      if Thread.isMainThread { MainActor.assumeIsolated { runRecovery() } }
      else { DispatchQueue.main.async(execute: runRecovery) }
    }
    _ = report.evicted
  }

  /// Pass bytesPerRow * height from the displayed frame, including any row alignment.
  /// Computes fair lookahead depth using cross-scope relative distance: protects every active scope's
  /// closer frames (`<= d`) while allowing any starved scope to reclaim another scope's strictly-further
  /// (`> d`) lookahead budget, accounting for actual per-slot body+overlay byte costs.
  func lookaheadDepth(frameBytes: Int, requested: Int, scope: UUID? = nil) -> Int {
    state.withLock { state in
      guard state.pressure != .critical, frameBytes > 0, requested > 0 else { return 0 }
      let cap = state.pressure == .warning ? min(requested, Self.warningLookaheadLimit) : requested
      let poolBudget = state.lookaheadPoolBudget()
      guard poolBudget > 0 else { return 0 }
      guard let scope else {
        let existing = state.protectedOtherScopeLookaheadBytes(upToDistance: Int.max, excluding: nil)
        let free = poolBudget - existing
        guard free > 0 else { return 0 }
        return min(cap, free / frameBytes)
      }
      let ownByDist = state.ownLookaheadBytesByRelativeDistance(for: scope)
      var cumulativeOwn = 0
      var bestDepth = 0
      for d in 1...cap {
        cumulativeOwn += max(frameBytes, ownByDist[d] ?? 0)
        let protectedOther = state.protectedOtherScopeLookaheadBytes(upToDistance: d, excluding: scope)
        if cumulativeOwn + protectedOther <= poolBudget {
          bestDepth = d
        } else {
          break
        }
      }
      return bestDepth
    }
  }

  /// Read-only test observability helper returning exact `(slotCount, keyCount)` for `scope`'s
  /// `.lookahead` claims across both `images` and `demands`.
  func lookaheadSlotStatsForTesting(scope: UUID?) -> (slots: Int, claims: Int) {
    state.withLock { state in
      let counts = state.ownerLookaheadSlotCounts(for: scope)
      return (counts.count, counts.values.reduce(0, +))
    }
  }

  func image(for key: FrameCacheKey) -> CGImage? {
    state.withLock { $0.touch(key, priority: .speculative) }
  }

  func prewarmHub(
    _ clips: [AnimatedWebPClip], assetRevision: UInt64, formId: String, decodeBucketPx: Int = 384
  ) {
    for clip in clips {
      let bucket = min(decodeBucketPx, max(clip.pixelWidth, clip.pixelHeight))
      let key = FrameCacheKey(assetIdentity: clip.url.path, assetRevision: assetRevision,
                              decodeBucketPx: bucket, frameIndex: 0)
      request(key, priority: .hub, hubFormId: formId, decode: {
        clip.decodeCGImage(at: 0, maxDimension: bucket)
      })
    }
  }

  /// Hits, injected immediate work and production misses return the original ticket, including
  /// the segment ordinal and frame sequence, even when several tickets join one pixel decode.
  @MainActor
  @discardableResult
  func requestFrame(
    _ frame: PlaybackFrameRequest, clip: AnimatedWebPClip, decodeBucketPx: Int,
    patch: AnimatedWebPClip? = nil, priority: FrameDecodePriority = .current,
    completion: @escaping @MainActor @Sendable (PlaybackFrameRequest, CGImage?) -> Void
  ) -> Bool {
    let bucket = min(decodeBucketPx, max(clip.pixelWidth, clip.pixelHeight))
    let key = FrameCacheKey(assetIdentity: clip.url.path, assetRevision: frame.identity.assetRevision,
                            decodeBucketPx: bucket, frameIndex: frame.frameIndex, patchIdentity: patch?.url.path)
    return request(key, priority: priority, kind: priority == .current ? .display : .prefetch, decode: {
      clip.decodeCGImage(at: frame.frameIndex, maxDimension: bucket, replacingRegionWith: patch)
    }, completion: { image in completion(frame, image) })
  }

  @discardableResult
  func request(
    _ key: FrameCacheKey, priority: FrameDecodePriority, kind: RequestKind = .prefetch,
    hubFormId: String? = nil, scope: UUID? = nil, lookaheadSlot: Int? = nil,
    decode: @escaping @Sendable () -> CGImage?, completion: Completion? = nil
  ) -> Bool {
    let consumer = completion.map { callback in
      Consumer(scope: scope, sequence: 0, first: false) { image, receipt in
        callback(image)
        if image != nil { receipt.markApplied() }
      }
    }
    return enqueue(
      key, priority: priority, kind: kind, hubFormId: hubFormId, scope: scope,
      lookaheadSlot: lookaheadSlot, decode: decode, consumer: consumer
    )
  }

  @discardableResult
  func requestForDisplay(
    _ key: FrameCacheKey, priority: FrameDecodePriority = .current, scope: UUID? = nil,
    sequence: UInt64 = 0, firstFrame: Bool = false,
    decode: @escaping @Sendable () -> CGImage?, completion: @escaping DisplayCompletion
  ) -> Bool {
    let consumer = Consumer(scope: scope, sequence: sequence, first: firstFrame, apply: completion)
    let kind: RequestKind = (priority == .current) ? .display : .prefetch
    return enqueue(key, priority: priority, kind: kind, hubFormId: nil, scope: scope, lookaheadSlot: nil, decode: decode, consumer: consumer)
  }

  /// Locked reservation, unlocked work, locked publication. No client code runs under the lock.
  private func enqueue(
    _ key: FrameCacheKey, priority: FrameDecodePriority, kind: RequestKind, hubFormId: String?,
    scope: UUID?, lookaheadSlot: Int?, decode: @escaping @Sendable () -> CGImage?, consumer: Consumer?
  ) -> Bool {
    let created = CACurrentMediaTime()
    let (reservation, reserveEvicted, reserveCancelled): (Reservation, [CGImage], Int) = state.withLock { state in
      var dropped: [CGImage] = []
      var cancelled = 0
      let result = state.reserve(
        key, priority: priority, kind: kind, hubFormId: hubFormId, scope: scope,
        lookaheadSlot: lookaheadSlot, decode: decode, consumer: consumer,
        evicted: &dropped, cancelled: &cancelled
      )
      return (result, dropped, cancelled)
    }
    if reserveCancelled > 0 { logger.recordCacheEvent(prefetchCancelled: reserveCancelled) }
    _ = reserveEvicted
    switch reservation {
    case .rejected:
      if kind == .display { logger.recordCacheEvent(displayRejected: 1) }
      else { logger.recordCacheEvent(prefetchRejected: 1) }
      return false
    case let .joined(promotedFromPrefetch):
      if kind == .display {
        logger.recordCacheEvent(displayJoin: 1, prefetchPromoted: promotedFromPrefetch ? 1 : 0)
      }
      return true
    case let .hit(image, generation):
      if kind == .display {
        logger.recordCacheEvent(displayHit: 1)
      }
      if let consumer {
        logger.recordWebPDecode(
          clip: (key.assetIdentity as NSString).lastPathComponent, frameIndex: key.frameIndex,
          ms: (CACurrentMediaTime() - created) * 1000, cacheHit: true, onMainThread: Thread.isMainThread,
          hasPatch: key.patchIdentity != nil)
        if Thread.isMainThread {
          MainActor.assumeIsolated { consumer.apply(image, FrameApplication()) }
        } else {
          DispatchQueue.main.async { [weak self] in
            guard let self, state.withLock({ $0.generation == generation }) else { return }
            consumer.apply(self.image(for: key), FrameApplication())
          }
        }
      }
    case let .start(job):
      if kind == .display { logger.recordCacheEvent(displayColdMiss: 1) }
      let queued = CACurrentMediaTime()
      let operation = scheduler.scheduleDecode(priority: priority) { [weak self] in
        guard let self else { return }
        // Queued blocks only carry the key and job. Withdrawing a pending demand
        // also releases its decode closure, even with an injected FIFO scheduler.
        let work = state.withLock { state -> ((@Sendable () -> CGImage?), RequestKind, Bool)? in
          guard state.owns(key, job), let demand = state.demands[key] else { return nil }
          state.demands[key]?.decoding = true
          return (demand.decode, demand.origin, !demand.consumers.isEmpty)
        }
        guard let (decode, origin, hadConsumersAtStart) = work else { return }
        let started = CACurrentMediaTime()
        let image = decode()
        let completed = CACurrentMediaTime()
        let (deliver, finishEvicted, finishCancelled): (Bool, [CGImage], Int) = state.withLock { state in
          var dropped: [CGImage] = []
          var cancelled = 0
          state.retiring[job.token] = nil
          guard state.owns(key, job) else { return (hadConsumersAtStart, dropped, cancelled) }
          state.demands[key]?.decoding = false
          guard state.demands[key]?.consumers.isEmpty == false else {
            _ = state.publish(key, image, evicted: &dropped, cancelled: &cancelled)
            return (hadConsumersAtStart, dropped, cancelled)
          }
          // Keep the result in the reservation, never in a main-queue closure. A
          // cancellation releases these pixels even while the main thread is busy.
          // Static files and row padding can exceed the bucket estimate. Reconcile
          // the real size before retaining a result, including pinned display pixels.
          let actual = image.map { $0.bytesPerRow * $0.height } ?? 0
          let oldCost = state.demands[key]?.cost ?? 0
          let other = state.reservedBytes - oldCost + state.heldBytes
          let fits = actual <= state.budget - other
          state.demands[key]?.ready = fits ? image : nil
          state.demands[key]?.cost = fits ? actual : 0
          state.reconcile(evicted: &dropped, cancelled: &cancelled, protecting: key)
          return (true, dropped, cancelled)
        }
        if finishCancelled > 0 { logger.recordCacheEvent(prefetchCancelled: finishCancelled) }
        if origin == .prefetch { logger.recordCacheEvent(prefetchDecode: 1) }
        _ = finishEvicted
        logger.recordWebPDecode(
          clip: (key.assetIdentity as NSString).lastPathComponent, frameIndex: key.frameIndex,
          ms: (completed - started) * 1000, cacheHit: false, onMainThread: Thread.isMainThread,
          hasPatch: key.patchIdentity != nil)
        guard deliver else { return }
        let apply: @MainActor @Sendable () -> Void = { [weak self, logger] in
          let received = CACurrentMediaTime()
          let locked: ((CGImage?, [Consumer])?, [CGImage], Int) = self?.state.withLock { state in
            var dropped: [CGImage] = []
            var cancelled = 0
            guard state.owns(key, job) else { return (nil, dropped, cancelled) }
            let pixels = state.demands[key]?.ready
            return ((pixels, state.publish(key, pixels, evicted: &dropped, cancelled: &cancelled)), dropped, cancelled)
          } ?? (nil, [], 0)
          if locked.2 > 0 { logger.recordCacheEvent(prefetchCancelled: locked.2) }
          let result = locked.0
          _ = locked.1
          let first = result?.1.contains(where: { $0.first }) == true
          let receipt = FrameApplication { applied in
            logger.recordAsyncStageTimestamps(
              kind: "frame", id: job.token, requestCreated: created, queueEnqueued: queued,
              executionStarted: started, completed: completed, mainReceived: received,
              applied: CACurrentMediaTime(), discarded: !applied, firstFrame: first)
          }
          guard let self, let (pixels, consumers) = result else { return }
          for consumer in consumers {
            guard state.withLock({ $0.generation == job.generation }) else { return }
            consumer.apply(pixels, receipt)
          }
        }
        if Thread.isMainThread { MainActor.assumeIsolated { apply() } }
        else { DispatchQueue.main.async(execute: apply) }
      }
      if let operation {
        state.withLock { state in
          guard state.owns(key, job) else { operation.cancel(); return }
          state.demands[key]?.operation = operation
          operation.queuePriority = state.demands[key]?.priority.queuePriority ?? .veryLow
        }
      }
    }
    return true
  }
}
