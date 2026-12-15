import Foundation

// MARK: - Plane 2A Default Adapter: Homeostatic Continuous Affect & Drive Engine

/// Continuously evolves 4 drives (`energy`, `mood`, `boredom`, `affection`) around Adult Naiwa's
/// cheeky/warm persona baseline, derives a human-readable emotion + inner monologue, and supports
/// live direct manipulation for white-box sandbox experimentation.
@MainActor
public final class HomeostaticAffectAdapter: AffectEngineAdapter {
  public let adapterId = "affect.homeostatic.v1"
  public let displayName = "稳态情感驱力引擎"
  public private(set) var health: AdapterHealth = .active
  public private(set) var currentState: AffectState

  private var lastReason: String = "稳态自然演化"

  public init(initialState: AffectState = AffectState()) {
    self.currentState = initialState
  }

  @discardableResult
  public func step(
    dt: TimeInterval,
    world: WorldState,
    currentIntent: String,
    focusProtected: Bool,
    satietyDrainRate: Double = 0.0,
    nowMs: Int64
  ) -> AffectState {
    let clampedDt = max(0.0, min(5.0, dt))
    guard clampedDt > 0 else { return currentState }

    var energy = currentState.energy
    var satiety = currentState.satiety
    var mood = currentState.mood
    var boredom = currentState.boredom
    var affection = currentState.affection

    // 1. Energy dynamics: active walking/dancing consumes energy; idle/think recovers gently
    let energyRate: Double
    switch currentIntent {
    case "dance.hip":
      energyRate = -0.95
    case "walk.strut":
      energyRate = -0.55
    case "walk.normal":
      energyRate = -0.30
    default:
      energyRate = (world.dayPhase == .lateNight) ? 0.14 : 0.36
    }
    energy = AffectState.clamp(energy + energyRate * clampedDt)

    // 1.5 Satiety dynamics (zero-punishment gentle drain driven by pluggable FeedingEngineAdapter)
    let clampedSatietyDrain = max(0.0, satietyDrainRate)
    satiety = AffectState.clamp(satiety - clampedSatietyDrain * clampedDt)

    // 2. Boredom dynamics: builds up while stationary idle; drops quickly during patrol/dance
    let boredomRate: Double
    switch currentIntent {
    case "walk.strut", "walk.normal":
      boredomRate = -2.2
    case "dance.hip":
      boredomRate = -3.0
    case "think.front":
      boredomRate = -0.5
    default:
      if focusProtected {
        boredomRate = 0.18
      } else if world.userPresence == .away || world.userPresence == .idle {
        boredomRate = 0.85
      } else {
        boredomRate = 0.55
      }
    }
    boredom = AffectState.clamp(boredom + boredomRate * clampedDt)

    // 3. Mood dynamics: gentle homeostatic drift toward baseline (~70, pulled down by extreme boredom or fatigue)
    var moodTarget = 70.0
    if boredom > 75 { moodTarget -= (boredom - 75) * 0.55 }
    if energy < 25 { moodTarget -= (25 - energy) * 0.45 }
    if currentIntent == "dance.hip" { moodTarget = 88.0 }
    if currentIntent == "walk.strut" { moodTarget = 82.0 }
    let moodDelta = (moodTarget - mood) * 0.025 * clampedDt
    mood = AffectState.clamp(mood + moodDelta)

    // 4. Affection gently warms during active companion time
    let affectionDelta = (world.userPresence == .active ? 0.03 : 0.0) * clampedDt
    affection = AffectState.clamp(affection + affectionDelta)

    let emotion = Self.deriveEmotion(
      energy: energy,
      satiety: satiety,
      mood: mood,
      boredom: boredom,
      focusProtected: focusProtected,
      currentIntent: currentIntent
    )
    let monologue = Self.composeMonologue(
      emotion: emotion,
      world: world,
      energy: energy,
      satiety: satiety,
      mood: mood,
      boredom: boredom,
      currentIntent: currentIntent
    )

    currentState = AffectState(
      energy: energy,
      satiety: satiety,
      mood: mood,
      boredom: boredom,
      affection: affection,
      energyTrend: Self.trend(for: energyRate, threshold: 0.08),
      satietyTrend: Self.trend(for: -clampedSatietyDrain, threshold: 0.005),
      moodTrend: Self.trend(for: moodDelta / max(0.01, clampedDt), threshold: 0.06),
      boredomTrend: Self.trend(for: boredomRate, threshold: 0.08),
      affectionTrend: Self.trend(for: affectionDelta / max(0.01, clampedDt), threshold: 0.01),
      emotion: emotion,
      innerMonologue: monologue,
      updatedAtMs: nowMs
    )
    lastReason = "持续演化 · \(emotion.label)"
    return currentState
  }

  @discardableResult
  public func apply(event: AffectEvent, world: WorldState, nowMs: Int64) -> AffectState {
    var energy = currentState.energy
    var satiety = currentState.satiety
    var mood = currentState.mood
    var boredom = currentState.boredom
    var affection = currentState.affection

    var eTrend: AffectTrend = .steady
    var sTrend: AffectTrend = .steady
    var mTrend: AffectTrend = .steady
    var bTrend: AffectTrend = .steady
    var aTrend: AffectTrend = .steady
    var overrideEmotion: DerivedEmotion?
    var overrideMonologue: String?

    switch event {
    case .singleTap(let rapidCount):
      boredom = AffectState.clamp(boredom - 14)
      bTrend = .falling
      if rapidCount >= 3 {
        mood = AffectState.clamp(mood - 11)
        mTrend = .falling
        overrideEmotion = .annoyed
        overrideMonologue = "连戳 \(rapidCount) 下了，本蛙有点小脾气！"
        lastReason = "连戳 \(rapidCount) 次触发略炸毛"
      } else {
        mood = AffectState.clamp(mood + 4)
        affection = AffectState.clamp(affection + 2.5)
        mTrend = .rising
        aTrend = .rising
        lastReason = "温和单击互动，心情与亲密上升"
      }

    case .doubleClickDance:
      boredom = AffectState.clamp(boredom - 28)
      mood = AffectState.clamp(mood + 12)
      affection = AffectState.clamp(affection + 4)
      energy = AffectState.clamp(energy - 5)
      bTrend = .falling
      mTrend = .rising
      aTrend = .rising
      eTrend = .falling
      overrideEmotion = .delighted
      overrideMonologue = "招牌顶胯舞开跳，全场看我！"
      lastReason = "双击跳顶胯舞，情绪高涨"

    case .pickupStart:
      boredom = AffectState.clamp(boredom - 10)
      energy = AffectState.clamp(energy - 2)
      bTrend = .falling
      overrideMonologue = "诶诶被拎起来了，轻轻放我下来～"
      lastReason = "被拎起拖拽"

    case .pickupDrop:
      mood = AffectState.clamp(mood + 2)
      affection = AffectState.clamp(affection + 1.5)
      mTrend = .rising
      aTrend = .rising
      lastReason = "安全落地"

    case .patrolCompleted:
      boredom = AffectState.clamp(boredom - 22)
      mood = AffectState.clamp(mood + 6)
      bTrend = .falling
      mTrend = .rising
      overrideEmotion = .smug
      overrideMonologue = "巡逻完毕，这片桌面依然归我管"
      lastReason = "巡逻完成，无聊度明显下降"

    case .danceCompleted:
      boredom = AffectState.clamp(boredom - 16)
      mood = AffectState.clamp(mood + 8)
      bTrend = .falling
      mTrend = .rising
      overrideEmotion = .delighted
      overrideMonologue = "刚才那段舞步简直满分"
      lastReason = "顶胯舞结束，得意洋洋"

    case .windowPerched(let appName):
      boredom = AffectState.clamp(boredom - 12)
      mood = AffectState.clamp(mood + 5)
      bTrend = .falling
      mTrend = .rising
      overrideEmotion = .smug
      overrideMonologue = "稳稳占领「\(appName)」窗口顶边！"
      lastReason = "成功落站到「\(appName)」顶边"

    case .windowDetachedByDrag:
      mood = AffectState.clamp(mood - 3)
      mTrend = .falling
      overrideMonologue = "好吧好吧，先回桌面待着不挡你"
      lastReason = "被拖离窗顶，回到桌面"

    case .userReturned(let awaySeconds):
      mood = AffectState.clamp(mood + 14)
      affection = AffectState.clamp(affection + 5)
      boredom = AffectState.clamp(boredom - 18)
      mTrend = .rising
      aTrend = .rising
      bTrend = .falling
      overrideEmotion = .delighted
      let mins = max(1, Int(round(awaySeconds / 60.0)))
      overrideMonologue = "你离开 \(mins) 分钟终于回来啦！"
      lastReason = "检测到主人离开 \(mins) 分钟后归来"

    case .userIdleLong:
      boredom = AffectState.clamp(boredom + 16)
      bTrend = .rising
      overrideMonologue = "好久没动静了，自己找点乐子吧…"
      lastReason = "主人长时间未操作，无聊度上升"

    case .fedSnack(let outcome):
      satiety = AffectState.clamp(satiety + outcome.satietyDelta)
      energy = AffectState.clamp(energy + outcome.energyDelta)
      mood = AffectState.clamp(mood + outcome.moodDelta)
      affection = AffectState.clamp(affection + outcome.affectionDelta)
      if outcome.accepted {
        boredom = AffectState.clamp(boredom - 10)
        bTrend = .falling
      }
      sTrend = Self.trend(for: outcome.satietyDelta, threshold: 0.5)
      eTrend = Self.trend(for: outcome.energyDelta, threshold: 0.5)
      mTrend = Self.trend(for: outcome.moodDelta, threshold: 0.5)
      aTrend = Self.trend(for: outcome.affectionDelta, threshold: 0.5)
      if outcome.triggersSpicyDance {
        overrideEmotion = .delighted
      } else if outcome.isPickyRepeat {
        overrideEmotion = .annoyed
      } else if outcome.accepted && outcome.moodDelta >= 12 {
        overrideEmotion = .delighted
      }
      overrideMonologue = outcome.reactionBubble
      lastReason = outcome.summary

    case .slowBrainImpulse(let moodDelta, let affectionDelta, let monologue):
      let mDelta = max(-12.0, min(12.0, moodDelta))
      let aDelta = max(-5.0, min(8.0, affectionDelta))
      mood = AffectState.clamp(mood + mDelta)
      affection = AffectState.clamp(affection + aDelta)
      boredom = AffectState.clamp(boredom - (abs(mDelta) > 0.1 || monologue != nil ? 6.0 : 0.0))
      mTrend = Self.trend(for: mDelta, threshold: 0.5)
      aTrend = Self.trend(for: aDelta, threshold: 0.5)
      bTrend = .falling
      if let monologue, !monologue.isEmpty {
        overrideMonologue = monologue
      }
      if mDelta <= -5 {
        overrideEmotion = .annoyed
      } else if mDelta >= 6 {
        overrideEmotion = .delighted
      }
      lastReason = "慢脑情绪演化（心情 \(mDelta >= 0 ? "+" : "")\(Int(round(mDelta))) · 亲密 \(aDelta >= 0 ? "+" : "")\(Int(round(aDelta)))）"

    case .manualOverride(let drive, let value):
      return setDrive(drive, to: value, world: world, nowMs: nowMs)
    }

    let derived = overrideEmotion ?? Self.deriveEmotion(
      energy: energy,
      satiety: satiety,
      mood: mood,
      boredom: boredom,
      focusProtected: world.isFocusProtectedRaw,
      currentIntent: "idle.front"
    )
    let monologue = overrideMonologue ?? Self.composeMonologue(
      emotion: derived,
      world: world,
      energy: energy,
      satiety: satiety,
      mood: mood,
      boredom: boredom,
      currentIntent: "idle.front"
    )

    currentState = AffectState(
      energy: energy,
      satiety: satiety,
      mood: mood,
      boredom: boredom,
      affection: affection,
      energyTrend: eTrend,
      satietyTrend: sTrend,
      moodTrend: mTrend,
      boredomTrend: bTrend,
      affectionTrend: aTrend,
      emotion: derived,
      innerMonologue: monologue,
      updatedAtMs: nowMs
    )
    return currentState
  }

  @discardableResult
  public func setDrive(_ drive: AffectDrive, to value: Double, world: WorldState, nowMs: Int64) -> AffectState {
    let clamped = AffectState.clamp(value)
    var energy = currentState.energy
    var satiety = currentState.satiety
    var mood = currentState.mood
    var boredom = currentState.boredom
    var affection = currentState.affection

    switch drive {
    case .energy: energy = clamped
    case .satiety: satiety = clamped
    case .mood: mood = clamped
    case .boredom: boredom = clamped
    case .affection: affection = clamped
    }

    let derived = Self.deriveEmotion(
      energy: energy,
      satiety: satiety,
      mood: mood,
      boredom: boredom,
      focusProtected: world.isFocusProtectedRaw,
      currentIntent: "idle.front"
    )
    let monologue = Self.composeMonologue(
      emotion: derived,
      world: world,
      energy: energy,
      satiety: satiety,
      mood: mood,
      boredom: boredom,
      currentIntent: "idle.front"
    )
    lastReason = "手动调节「\(drive.label)」至 \(Int(round(clamped)))"
    currentState = AffectState(
      energy: energy,
      satiety: satiety,
      mood: mood,
      boredom: boredom,
      affection: affection,
      energyTrend: drive == .energy ? Self.trend(for: clamped - currentState.energy, threshold: 0.5) : .steady,
      satietyTrend: drive == .satiety ? Self.trend(for: clamped - currentState.satiety, threshold: 0.5) : .steady,
      moodTrend: drive == .mood ? Self.trend(for: clamped - currentState.mood, threshold: 0.5) : .steady,
      boredomTrend: drive == .boredom ? Self.trend(for: clamped - currentState.boredom, threshold: 0.5) : .steady,
      affectionTrend: drive == .affection ? Self.trend(for: clamped - currentState.affection, threshold: 0.5) : .steady,
      emotion: derived,
      innerMonologue: monologue,
      updatedAtMs: nowMs
    )
    return currentState
  }

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .affect,
      health: health,
      summary: "\(currentState.emotion.label) · \(lastReason)",
      metrics: [
        "精力": "\(Int(round(currentState.energy)))",
        "饱食": "\(Int(round(currentState.satiety)))",
        "心情": "\(Int(round(currentState.mood)))",
        "无聊": "\(Int(round(currentState.boredom)))",
        "亲密": "\(Int(round(currentState.affection)))",
      ],
      updatedAtMs: nowMs
    )
  }

  private static func trend(for rate: Double, threshold: Double) -> AffectTrend {
    if rate > threshold { return .rising }
    if rate < -threshold { return .falling }
    return .steady
  }

  private static func deriveEmotion(
    energy: Double,
    satiety: Double,
    mood: Double,
    boredom: Double,
    focusProtected: Bool,
    currentIntent: String
  ) -> DerivedEmotion {
    if focusProtected { return .focusedGuard }
    if mood < 38 { return .annoyed }
    if energy < 26 { return .drowsy }
    if satiety < 28 { return .hungry }
    if currentIntent == "emotion.laugh" || currentIntent == "emotion.happy" || currentIntent == "action.rain_walk" || currentIntent == "dance.hip" || mood >= 84 { return .delighted }
    if boredom >= 64 { return .restless }
    if mood >= 64 { return .smug }
    return .content
  }

  private static func composeMonologue(
    emotion: DerivedEmotion,
    world: WorldState,
    energy: Double,
    satiety: Double,
    mood: Double,
    boredom: Double,
    currentIntent: String
  ) -> String {
    if currentIntent == "sit.ledge" { return "坐在边上托腮晃腿，安静陪你" }
    if currentIntent == "action.rain_walk" { return "不管啦，在雨里撒欢跑一圈！" }
    if currentIntent == "emotion.happy" { return "偷偷嘴角上扬，今天心情不错" }
    if currentIntent == "emotion.laugh" { return "哈哈哈哈憋不住了，瞬间破防！" }
    if currentIntent == "walk.strut" { return "正在拽步巡逻，气场全开！" }
    if currentIntent == "walk.normal" { return "半眯着眼慢慢晃两步，顺便巡视下领地" }
    if currentIntent == "dance.hip" { return "左右顶胯，节奏拿捏得死死的" }
    switch emotion {
    case .focusedGuard:
      return "你在专注「\(world.frontmostAppName)」，我先安静守候"
    case .annoyed:
      return "心情跌到 \(Int(round(mood))) 了，先别老戳我嘛"
    case .drowsy:
      return "精力只剩 \(Int(round(energy)))，待在原地回回血…"
    case .hungry:
      return "饱食降到 \(Int(round(satiety))) 了，肚子咕噜噜想啃小饼干…"
    case .delighted:
      return "此刻超开心，随时准备整点活！"
    case .restless:
      return "无聊值飙到 \(Int(round(boredom))) 了，真想出去拽两圈"
    case .smug:
      return world.appCategory == .coding
        ? "陪你在 \(world.frontmostAppName) 写代码，稳得很"
        : "状态满格，得意地巡视桌面领地"
    case .content:
      return "安安静静晒会儿暖阳，挺惬意"
    }
  }
}

// MARK: - Plane 2B Default Adapter: Layered Working + Episodic + Persistent Profile Memory

@MainActor
public final class LayeredMemoryStore: MemoryStoreAdapter {
  public let adapterId = "memory.layered.v1"
  public let displayName = "三层记忆引擎（工作/情景/档案）"
  public private(set) var health: AdapterHealth = .active

  private weak var stateStore: PetStateStore?
  private var workingItems: [WorkingMemoryItem] = []
  private var recentPokeTimestampsMs: [Int64] = []
  private var episodic: EpisodicSummary
  private var persistentAffection: Double
  private var lifetimeInteractions: Int

  public init(stateStore: PetStateStore? = nil) {
    self.stateStore = stateStore
    let profile = stateStore?.profile
    self.persistentAffection = profile?.metrics["affection"] ?? 55
    self.lifetimeInteractions = Int(profile?.metrics["lifetime_interactions"] ?? 0)
    self.episodic = EpisodicSummary(dateKey: Self.todayKey())
  }

  public func pruneExpired(nowMs: Int64) {
    workingItems.removeAll { $0.expiresAtMs <= nowMs }
    recentPokeTimestampsMs.removeAll { nowMs - $0 > 8_000 }
  }

  public func snapshot(nowMs: Int64) -> MemorySnapshot {
    pruneExpired(nowMs: nowMs)
    return MemorySnapshot(
      workingItems: workingItems,
      episodic: episodic,
      rapidPokeCount: recentPokeTimestampsMs.count,
      persistentAffection: persistentAffection,
      lifetimeInteractions: lifetimeInteractions
    )
  }

  public func recordWorking(
    kind: String,
    title: String,
    detail: String,
    ttlSeconds: Double,
    intensity: Double = 1.0,
    nowMs: Int64
  ) {
    pruneExpired(nowMs: nowMs)
    // Deduplicate same memory kind by refreshing with latest detail & TTL
    workingItems.removeAll { $0.kind == kind }
    workingItems.insert(
      WorkingMemoryItem(
        kind: kind,
        title: title,
        detail: detail,
        createdAtMs: nowMs,
        ttlSeconds: ttlSeconds,
        intensity: intensity
      ),
      at: 0
    )
    if workingItems.count > 12 {
      workingItems.removeLast(workingItems.count - 12)
    }
  }

  public func recordPoke(nowMs: Int64) -> Int {
    pruneExpired(nowMs: nowMs)
    recentPokeTimestampsMs.append(nowMs)
    let count = recentPokeTimestampsMs.count
    episodic.tapCount += 1
    lifetimeInteractions += 1
    if count >= 3 {
      recordWorking(
        kind: "rapid_poke",
        title: "连续被戳 \(count) 次",
        detail: count >= 6 ? "8 秒内连戳 \(count) 次，进入轻微炸毛记忆" : "8 秒内连戳 \(count) 次，注意到你在逗我",
        ttlSeconds: 22,
        intensity: min(2.0, Double(count) * 0.35),
        nowMs: nowMs
      )
    } else {
      recordWorking(
        kind: "recent_tap",
        title: "刚被轻轻点了一下",
        detail: "记住了这次互动",
        ttlSeconds: 16,
        intensity: 0.6,
        nowMs: nowMs
      )
    }
    persistMetrics(nowMs: nowMs)
    return count
  }

  /// Atomically consumes the sliding rapid-poke buffer after a threshold state fires (Edge-Triggered & Consume),
  /// preventing stale poke counts from re-triggering boundary states on subsequent normal taps.
  public func consumeRecentPokes(clearWorkingTag: Bool = false) {
    recentPokeTimestampsMs.removeAll()
    if clearWorkingTag {
      workingItems.removeAll { $0.kind == "rapid_poke" }
    }
  }

  public func recordEpisodicEvent(_ kind: String, nowMs: Int64) {
    switch kind {
    case "patrol":
      episodic.patrolCount += 1
    case "dance":
      episodic.danceCount += 1
      lifetimeInteractions += 1
    case "perch":
      episodic.perchCount += 1
    case "feed":
      episodic.feedCount += 1
      lifetimeInteractions += 1
    case "return_greeting":
      episodic.returnGreetings += 1
    default:
      break
    }
    persistMetrics(nowMs: nowMs)
  }

  public func syncPersistentAffection(_ value: Double) {
    persistentAffection = AffectState.clamp(value)
    persistMetrics(nowMs: CoreClock.nowMs())
  }

  public func clearWorkingMemory() {
    workingItems.removeAll()
    recentPokeTimestampsMs.removeAll()
  }

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    pruneExpired(nowMs: nowMs)
    return AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .memory,
      health: health,
      summary: "工作记忆 \(workingItems.count) 条 · 今日互动 \(episodic.tapCount) 次 · 巡逻 \(episodic.patrolCount) 次",
      metrics: [
        "工作记忆": "\(workingItems.count) 条",
        "今日点击": "\(episodic.tapCount)",
        "今日巡逻": "\(episodic.patrolCount)",
        "今日上窗": "\(episodic.perchCount)",
      ],
      updatedAtMs: nowMs
    )
  }

  private func persistMetrics(nowMs: Int64) {
    guard let stateStore else { return }
    let roundedAffection = round(persistentAffection * 10) / 10
    if stateStore.profile.metrics["affection"] != roundedAffection {
      _ = stateStore.apply(DomainEvent(
        type: DomainEventType.metricSet,
        source: .localSystem,
        payload: ["key": .string("affection"), "value": .number(roundedAffection)],
        timestampMs: nowMs
      ), evaluateTransitions: false)
    }
    let interactions = Double(lifetimeInteractions)
    if stateStore.profile.metrics["lifetime_interactions"] != interactions {
      _ = stateStore.apply(DomainEvent(
        type: DomainEventType.metricSet,
        source: .localSystem,
        payload: ["key": .string("lifetime_interactions"), "value": .number(interactions)],
        timestampMs: nowMs
      ), evaluateTransitions: false)
    }
  }

  private static func todayKey() -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: Date())
  }
}
