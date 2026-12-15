import Cocoa
import CoreGraphics
import Foundation
import Observation
import PetCore

public enum ScheduleTriggerKind: Sendable, Codable, Equatable {
  /// Repeats every `minutes`. When `activeUsageOnly` is true, pauses automatically while user is idle or Mac sleeps.
  case interval(minutes: Int, activeUsageOnly: Bool)
  /// Fires at wall-clock `hour:minute` on specified weekdays (`1=Sun ... 7=Sat`; empty = every day).
  case dailyClock(hour: Int, minute: Int, weekdays: Set<Int>)
  /// Fires once at Unix epoch timestamp (`ms`), then auto-disables.
  case oneShot(fireAtEpochMs: Int64)
}

public struct ScheduledRule: Sendable, Identifiable, Equatable {
  public let id: String
  public let moduleId: String
  public var title: String
  public var message: String
  public var presentationIntent: String?
  /// `"gentle"` (defers in fullscreen/meetings) or `"strict"` (fires on time).
  public var urgency: String
  public var trigger: ScheduleTriggerKind
  public var enabled: Bool
  public var ttlMs: Int64

  public init(
    id: String,
    moduleId: String,
    title: String,
    message: String,
    presentationIntent: String? = nil,
    urgency: String = "gentle",
    trigger: ScheduleTriggerKind,
    enabled: Bool = true,
    ttlMs: Int64 = 1_800_000
  ) {
    self.id = id
    self.moduleId = moduleId
    self.title = title
    self.message = message
    self.presentationIntent = presentationIntent
    self.urgency = urgency
    self.trigger = trigger
    self.enabled = enabled
    self.ttlMs = ttlMs
  }
}

/// Core L1 Time & Active-Usage Scheduler Service shared by all capability modules.
/// Respects system sleep/lock (`SystemLifecycleGuard`) and HID user activity so
/// "sit for 30 minutes -> drink water" never counts overnight sleep or walks away!
@MainActor
@Observable
public final class PetSchedulerService: SignalProducer {
  public static let reminderDueGentleSignalKind = "schedule.reminder.due.gentle"
  public static let reminderDueStrictSignalKind = "schedule.reminder.due.strict"

  public let producerId = "core.scheduler"
  public private(set) var tickRevision: Int = 0

  @ObservationIgnored private var sink: (@MainActor (PetSignal) -> Void)?
  @ObservationIgnored private var blackboard: (any ContextBlackboard)?
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var isStarted = false
  @ObservationIgnored private var isSystemSuspended = false
  @ObservationIgnored private var suspendedAt: Date?
  public private(set) var isActiveUsagePaused = false
  @ObservationIgnored var onRuleDue: ((ScheduledRule, Date, Bool, Bool) -> Void)?
  @ObservationIgnored var onPreCue: ((ScheduledRule) -> Void)?
  @ObservationIgnored var onTick: (() -> Void)?
  @ObservationIgnored private var preCuedIds: Set<String> = []
  @ObservationIgnored private var lastClockCheck: Date?
  @ObservationIgnored private var lastTimerUptime: TimeInterval?

  var scheduledRuleCount: Int { rules.count }
  var isTimerRunning: Bool { timer != nil }
  func isSnoozed(ruleId: String) -> Bool { snoozeUntilMs[ruleId] != nil }

  @ObservationIgnored private var rules: [String: ScheduledRule] = [:]
  @ObservationIgnored private var elapsedIntervalSeconds: [String: TimeInterval] = [:]
  @ObservationIgnored private var snoozeUntilMs: [String: Int64] = [:]
  @ObservationIgnored private var lastFiredClockMinuteKey: [String: String] = [:]
  @ObservationIgnored private var firedOneShotIds: Set<String> = []
  @ObservationIgnored private let idleThresholdSeconds: TimeInterval = 300 // 5 min idle pauses active counter
  @ObservationIgnored private let naturalBreakResetSeconds: TimeInterval = 600 // 10+ min away resets sitting timer

  public var onOneShotFired: (@MainActor (_ ruleId: String) -> Void)?

  public init() {}

  public func start(emittingTo sink: @escaping @MainActor (PetSignal) -> Void, blackboard: any ContextBlackboard) {
    self.sink = sink
    self.blackboard = blackboard
    isStarted = true
    updateTimerState()
  }

  public func stop() {
    isStarted = false
    stopTimer()
    sink = nil
    blackboard = nil
  }

  public func setSuspendedForSystemSleep(_ suspended: Bool, now: Date = Date()) {
    guard suspended != isSystemSuspended else { return }
    isSystemSuspended = suspended
    if suspended {
      suspendedAt = now
      stopTimer()
      return
    }

    let sleptAt = suspendedAt ?? now
    suspendedAt = nil
    lastClockCheck = now
    preCuedIds.removeAll()
    let ordered = rules.values.filter(\.enabled).sorted { $0.id < $1.id }
    for rule in ordered {
      if case .interval(_, let activeOnly) = rule.trigger, activeOnly {
        elapsedIntervalSeconds[rule.id] = 0
      }
      let snoozed = snoozeUntilMs[rule.id].map(Self.date)
      let due: Date?
      switch rule.trigger {
      case .oneShot(let time): due = snoozed ?? Self.date(time)
      case .dailyClock(let hour, let minute, let weekdays):
        due = snoozed ?? Self.nextClockDate(hour: hour, minute: minute, weekdays: weekdays,
                                           after: max(sleptAt, now.addingTimeInterval(-Double(rule.ttlMs) / 1000 - 1)))
      case .interval: due = snoozed
      }
      guard let due, due <= now else { continue }
      if snoozed != nil { snoozeUntilMs.removeValue(forKey: rule.id) }
      if case .dailyClock = rule.trigger, snoozed == nil {
        if lastFiredClockMinuteKey[rule.id] == Self.clockMinuteKey(due) { continue }
        lastFiredClockMinuteKey[rule.id] = Self.clockMinuteKey(due)
      }
      if rule.urgency == "strict", due >= sleptAt,
         now.timeIntervalSince(due) <= Double(rule.ttlMs) / 1000 {
        emitRuleDue(rule, due: due, missedDuringSleep: true)
      }
      if case .oneShot = rule.trigger { finishOneShot(rule.id) }
    }
    tickRevision += 1
    updateTimerState()
  }

  public func registerRule(_ rule: ScheduledRule) {
    let previous = rules[rule.id]
    rules[rule.id] = rule
    if previous?.trigger != rule.trigger {
      elapsedIntervalSeconds[rule.id] = 0
      firedOneShotIds.remove(rule.id)
      preCuedIds.remove(rule.id)
      lastFiredClockMinuteKey.removeValue(forKey: rule.id)
    } else if elapsedIntervalSeconds[rule.id] == nil {
      elapsedIntervalSeconds[rule.id] = 0
    }
    updateTimerState()
    tickRevision += 1
  }

  public func unregisterRule(id: String) {
    rules.removeValue(forKey: id)
    preCuedIds.remove(id)
    elapsedIntervalSeconds.removeValue(forKey: id)
    snoozeUntilMs.removeValue(forKey: id)
    lastFiredClockMinuteKey.removeValue(forKey: id)
    firedOneShotIds.remove(id)
    updateTimerState()
    tickRevision += 1
  }

  public func unregisterAllRules(forModule moduleId: String) {
    let ids = rules.values.filter { $0.moduleId == moduleId }.map(\.id)
    for id in ids {
      unregisterRule(id: id)
    }
  }

  public func resetCountdown(ruleId: String) {
    guard rules[ruleId] != nil else { return }
    elapsedIntervalSeconds[ruleId] = 0
    preCuedIds.remove(ruleId)
    snoozeUntilMs.removeValue(forKey: ruleId)
    tickRevision += 1
  }

  public func snooze(ruleId: String, minutes: Int) {
    guard rules[ruleId] != nil else { return }
    let clamped = max(1, minutes)
    preCuedIds.remove(ruleId)
    snoozeUntilMs[ruleId] = CoreClock.nowMs() + Int64(clamped) * 60_000
    tickRevision += 1
  }

  public func triggerNow(ruleId: String) {
    guard let rule = rules[ruleId] else { return }
    emitRuleDue(rule, isManualTest: true)
  }

  public func remainingSeconds(for ruleId: String) -> Int? {
    guard let rule = rules[ruleId], rule.enabled else { return nil }
    let nowMs = CoreClock.nowMs()
    if let snoozeTarget = snoozeUntilMs[ruleId], snoozeTarget > nowMs {
      return Int(ceil(Double(snoozeTarget - nowMs) / 1000.0))
    }
    switch rule.trigger {
    case .interval(let minutes, _):
      let total = Double(max(1, minutes)) * 60
      let elapsed = elapsedIntervalSeconds[ruleId] ?? 0
      return max(0, Int(ceil(total - elapsed)))
    case .oneShot(let fireAtMs):
      if firedOneShotIds.contains(ruleId) { return nil }
      return max(0, Int(ceil(Double(fireAtMs - nowMs) / 1000.0)))
    case .dailyClock(let hour, let minute, let weekdays):
      let now = Date()
      return Self.nextClockDate(hour: hour, minute: minute, weekdays: weekdays, after: now)
        .map { Int(ceil($0.timeIntervalSince(now))) }
    }
  }

  // MARK: - Deterministic Tick (testable directly!)

  public func stepTick(
    dt: TimeInterval = 1.0,
    nowDate: Date = Date(),
    hidIdleSeconds: TimeInterval? = nil
  ) {
    guard !isSystemSuspended else { return }
    let activeEnabledRules = rules.values.filter(\.enabled).sorted { $0.id < $1.id }
    let idleSec = hidIdleSeconds ?? Self.currentHIDIdleSeconds()
    isActiveUsagePaused = idleSec >= idleThresholdSeconds
    let previousClockCheck = lastClockCheck ?? nowDate.addingTimeInterval(-max(1, dt))
    lastClockCheck = nowDate

    for rule in activeEnabledRules {
      if let snoozeTarget = snoozeUntilMs[rule.id] {
        let due = Self.date(snoozeTarget)
        if nowDate >= due {
          snoozeUntilMs.removeValue(forKey: rule.id)
          preCuedIds.remove(rule.id)
          emitRuleDue(rule, due: due)
        } else {
          preCue(rule, seconds: due.timeIntervalSince(nowDate))
        }
        continue
      }

      switch rule.trigger {
      case .interval(let minutes, let activeOnly):
        if activeOnly && idleSec >= naturalBreakResetSeconds {
          elapsedIntervalSeconds[rule.id] = 0
          preCuedIds.remove(rule.id)
        }
        guard !activeOnly || !isActiveUsagePaused else { continue }
        let remaining = Double(max(1, minutes)) * 60 - (elapsedIntervalSeconds[rule.id] ?? 0) - dt
        if remaining <= 0 {
          elapsedIntervalSeconds[rule.id] = 0
          preCuedIds.remove(rule.id)
          emitRuleDue(rule, due: nowDate)
        } else {
          elapsedIntervalSeconds[rule.id, default: 0] += dt
          preCue(rule, seconds: remaining)
        }

      case .dailyClock(let hour, let minute, let weekdays):
        let minuteStart = Calendar.current.dateInterval(of: .minute, for: nowDate)?.start ?? nowDate
        let lookback = min(previousClockCheck, minuteStart.addingTimeInterval(-0.001))
        guard let due = Self.nextClockDate(hour: hour, minute: minute, weekdays: weekdays,
                                          after: max(lookback, nowDate.addingTimeInterval(-Double(rule.ttlMs) / 1000))) else { continue }
        if due <= nowDate {
          let key = Self.clockMinuteKey(due)
          guard lastFiredClockMinuteKey[rule.id] != key else { continue }
          lastFiredClockMinuteKey[rule.id] = key
          preCuedIds.remove(rule.id)
          emitRuleDue(rule, due: due)
        } else {
          preCue(rule, seconds: due.timeIntervalSince(nowDate))
        }

      case .oneShot(let fireAtMs):
        guard !firedOneShotIds.contains(rule.id) else { continue }
        let due = Self.date(fireAtMs)
        if nowDate >= due {
          if nowDate.timeIntervalSince(due) <= Double(rule.ttlMs) / 1000 {
            emitRuleDue(rule, due: due)
          }
          finishOneShot(rule.id)
        } else {
          preCue(rule, seconds: due.timeIntervalSince(nowDate))
        }
      }
    }

    if !activeEnabledRules.isEmpty { tickRevision += 1 }
    onTick?()
  }

  private func finishOneShot(_ id: String) {
    firedOneShotIds.insert(id)
    preCuedIds.remove(id)
    onOneShotFired?(id)
  }

  private func preCue(_ rule: ScheduledRule, seconds: TimeInterval) {
    if rule.urgency != "strict", Int(ceil(seconds)) == 6, preCuedIds.insert(rule.id).inserted {
      onPreCue?(rule)
    }
  }

  private static func date(_ epochMs: Int64) -> Date {
    Date(timeIntervalSince1970: Double(epochMs) / 1000)
  }

  private static func clockMinuteKey(_ date: Date) -> String {
    String(Int64(floor(date.timeIntervalSince1970 / 60)))
  }

  private static func nextClockDate(hour: Int, minute: Int, weekdays: Set<Int>, after date: Date) -> Date? {
    let calendar = Calendar.current
    let components = DateComponents(hour: hour, minute: minute, second: 0)
    var cursor = date
    for _ in 0..<8 {
      guard let next = calendar.nextDate(after: cursor, matching: components, matchingPolicy: .nextTime) else { return nil }
      if weekdays.isEmpty || weekdays.contains(calendar.component(.weekday, from: next)) { return next }
      cursor = next
    }
    return nil
  }

  private func emitRuleDue(_ rule: ScheduledRule, isManualTest: Bool = false,
                           due: Date = Date(), missedDuringSleep: Bool = false) {
    onRuleDue?(rule, due, missedDuringSleep, isManualTest)
    let effectiveUrgency = isManualTest ? "strict" : rule.urgency
    let kind = (effectiveUrgency == "strict")
      ? Self.reminderDueStrictSignalKind
      : Self.reminderDueGentleSignalKind
    let signal = PetSignal(
      kind: kind,
      source: .capabilityModule,
      actor: .system,
      targetActorId: ActorRef.primaryPet.id,
      payload: [
        "moduleId": .string(rule.moduleId),
        "ruleId": .string(rule.id),
        "title": .string(rule.title),
        "message": .string(rule.message),
        "presentationIntent": rule.presentationIntent.map(JSONValue.string) ?? .null,
        "urgency": .string(effectiveUrgency),
        "isManualTest": .bool(isManualTest),
      ],
      dedupeKey: "reminder:\(rule.id)",
      ttlMs: rule.ttlMs
    )
    sink?(signal)
  }

  private func updateTimerState() {
    let hasEnabled = rules.values.contains(where: \.enabled)
    if isStarted && !isSystemSuspended && hasEnabled {
      if timer == nil {
        lastTimerUptime = ProcessInfo.processInfo.systemUptime
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
          Task { @MainActor [weak self] in
            guard let self, self.timer != nil else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = self.lastTimerUptime.map { max(0, now - $0) } ?? 1
            self.lastTimerUptime = now
            self.stepTick(dt: elapsed)
          }
        }
        t.tolerance = 0.25
        RunLoop.main.add(t, forMode: .common)
        timer = t
      }
    } else {
      stopTimer()
    }
  }

  private func stopTimer() {
    timer?.invalidate()
    timer = nil
    lastTimerUptime = nil
  }

  private static func currentHIDIdleSeconds() -> TimeInterval {
    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
  }
}
