import AppKit
import Observation
import PetCore
import QuartzCore
import SwiftUI

@MainActor
struct MiniGameDescriptor: Identifiable {
  let id: String
  let title: String
  let makeView: (MiniGameCapabilityModule, ThemeController) -> AnyView

  static let cryingNaiwa = MiniGameDescriptor(id: "crying_naiwa", title: "寻找流泪的奶蛙") { module, theme in
    AnyView(CryingNaiwaGameView(module: module, theme: theme))
  }
}

@MainActor
@Observable
final class MiniGameCapabilityModule: PetCapabilityModule {
  enum RoundPhase { case playing, celebrating, won }

  struct Tap {
    let frogID: Int
    let time: Double
    let tag: String
  }

  struct TeaseOffer: Equatable {
    let attempt: Int
    let targetHintStage: Int
    let message: String
    let acceptTitle: String
    let declineTitle: String
  }

  static let celebrationDuration = 0.55
  static let firstTeaseElapsedThreshold = 20.0
  static let firstTeaseMistakeThreshold = 4
  static let firstTeaseMistakeMinElapsed = 10.0
  static let secondTeaseCooldownSeconds = 18.0
  static let thirdTeaseCooldownSeconds = 20.0
  static let recurringTeaseCooldownSeconds = 25.0
  static let teaseMistakeFastTrackDelta = 3
  static let teaseMistakeFastTrackMinWait = 8.0
  static let maxHintStage = 3
  static let cryingFrogAvoidancePaddingPt: CGFloat = 110.0
  private static let games = [MiniGameDescriptor.cryingNaiwa]
  private static let scripts = ["found", "streak", "hint"].map { name in
    PetSceneScript(intentId: "plugin.game.\(name)", displayName: "寻找流泪的奶蛙",
                   playbackKind: .oneShot, pokePolicy: .ignore, petRubPolicy: .ignore, qbePolicy: nil)
  }

  let descriptor = CapabilityModuleDescriptor(
    id: CapabilityModuleId.miniGame,
    displayName: "桌面小游戏",
    tagline: "在活体奶蛙海里找出偷偷流泪的那一只",
    detailDescription: "8档难度 + 可扩大巨幕画布的粘土奶蛙海，附带高倍放大镜与桌面奶蛙互动反应。",
    categoryLabel: "休闲",
    iconKind: .arcadeGame,
    defaultEnabled: false
  )
  private var game: MiniGameDescriptor { Self.games[0] }
  var menuTitle: String { "小游戏 · \(game.title)" }

  private(set) var isActive = false
  private(set) var isViewVisible = false
  @ObservationIgnored private var suspension = CapabilitySuspension()
  private(set) var isSuspended = false
  private(set) var difficulty: CryingNaiwaDifficulty = .classic
  private(set) var canvasSize: CryingNaiwaCanvasSize = .standard
  private(set) var board: CryingNaiwaBoard?
  private(set) var phase: RoundPhase = .playing
  private(set) var elapsedSeconds = 0.0
  private(set) var mistakeCount = 0
  private(set) var streakCount = 0
  private(set) var hintStage = 0
  private(set) var hintTime: Double?
  private(set) var isHintUnlocked = false
  private(set) var teaseOffer: TeaseOffer?
  private(set) var teaseOfferCount = 0
  private(set) var stats = CryingNaiwaStats()
  private(set) var isNewRecordThisRound = false
  private(set) var taps: [Int: Tap] = [:]
  private(set) var celebrationStart: Double?
  private(set) var snapshotDifficulty: CryingNaiwaDifficulty?
  private(set) var snapshotCanvasSize: CryingNaiwaCanvasSize?
  private(set) var snapshotSeed: UInt64?
  private(set) var snapshotForceWon = false
  var loupeToggled = false

  @ObservationIgnored private weak var runtimeContext: CapabilityRuntimeContext?
  @ObservationIgnored private var statsURL: URL?
  @ObservationIgnored private var clockTask: Task<Void, Never>?
  @ObservationIgnored private var resumedAt: Double?
  @ObservationIgnored private var accumulatedTime = 0.0
  @ObservationIgnored private var announcedRound = false
  @ObservationIgnored private var lastTeaseResolvedAt: Double?
  @ObservationIgnored private var mistakesAtLastTease = 0
  @ObservationIgnored private var boardScreenRect: NSRect?
  @ObservationIgnored private var disabledHintCache: (loaded: Bool, value: String?) = (false, nil)

  var isClockRunning: Bool { clockTask != nil }
  var isSnapshot: Bool { snapshotSeed != nil }
  var isAnimating: Bool { isActive && isViewVisible && !isSuspended && !isSnapshot && phase != .won }
  var canUseHint: Bool { phase == .playing && hintStage < Self.maxHintStage && isHintUnlocked }

  func updateBoardScreenRect(_ rect: NSRect?) {
    boardScreenRect = rect
  }

  /// Exact screen-space avoidance rectangle centered on the real crying frog (±110pt) so desktop Naiwa
  /// jumping beside the game window NEVER blocks the player's view of the crying frog.
  func cryingFrogAvoidanceScreenRect(windowFrame: NSRect?) -> NSRect? {
    guard let board else { return nil }
    let refRect = boardScreenRect ?? windowFrame
    guard let refRect, refRect.width > 20, refRect.height > 20 else { return nil }
    let frogX = refRect.minX + board.cryingFrog.center.x * refRect.width
    // SwiftUI board Y is top-down while macOS screen Y is bottom-up
    let frogY = refRect.maxY - board.cryingFrog.center.y * refRect.height
    let pad = Self.cryingFrogAvoidancePaddingPt
    return NSRect(x: frogX - pad, y: frogY - pad, width: pad * 2, height: pad * 2)
  }

  /// Escalating expansion pose performed by desktop Naiwa across tease rounds 1..4+.
  static func tauntPoseIntent(forAttempt attempt: Int) -> String {
    switch attempt {
    case 1: return NaiwaExpansionPoseCatalog.fingerWag
    case 2: return NaiwaExpansionPoseCatalog.defiance
    case 3: return NaiwaExpansionPoseCatalog.armsCrossed
    default: return NaiwaExpansionPoseCatalog.chinRestSquat
    }
  }

  func bindRuntime(_ context: CapabilityRuntimeContext) {
    runtimeContext = context
    statsURL = context.modulesRootDirectory.appendingPathComponent(descriptor.id, isDirectory: true)
      .appendingPathComponent("crying_naiwa_stats.json")
    disabledHintCache = (false, nil)
  }

  func activate(context: CapabilityRuntimeContext) {
    guard !isActive, let pack = context.pluginPackDirectory(for: descriptor.id),
          context.mountPluginAssets(moduleId: descriptor.id, packDirectory: pack, sceneScripts: Self.scripts) else { return }
    bindRuntime(context)
    stats = readStats() ?? CryingNaiwaStats()
    canvasSize = stats.lastCanvasSize
    isActive = true
    startRound(difficulty: stats.lastDifficulty, canvasSize: stats.lastCanvasSize)
  }

  func deactivate(context: CapabilityRuntimeContext) {
    guard isActive else { return }
    isActive = false
    disabledHintCache = (false, nil)
    setViewVisible(false)
    suspension = CapabilitySuspension()
    isSuspended = false
    runtimeContext?.onRequestMiniGameCanvasSize?(nil)
    pauseClock(at: CACurrentMediaTime())
    syncArbitration()
    context.unmountPluginAssets(moduleId: descriptor.id)
    board = nil
    taps.removeAll()
    hintTime = nil
    isHintUnlocked = false
    teaseOffer = nil
    teaseOfferCount = 0
    lastTeaseResolvedAt = nil
    mistakesAtLastTease = 0
    boardScreenRect = nil
    celebrationStart = nil
    streakCount = 0
    loupeToggled = false
    snapshotDifficulty = nil
    snapshotCanvasSize = nil
    snapshotSeed = nil
    snapshotForceWon = false
  }

  func contributedTabs() -> [CapabilityTabDescriptor] {
    guard isActive else { return [] }
    return [CapabilityTabDescriptor(routeId: PetHubRouteId.miniGameHub, moduleId: descriptor.id,
                                    title: "游戏", tooltip: game.title, iconKind: .arcadeGame)]
  }

  func makeTabView(routeId: String, context: CapabilityRuntimeContext) -> AnyView? {
    guard isActive, routeId == PetHubRouteId.miniGameHub else { return nil }
    return game.makeView(self, context.themeController)
  }

  func quickSurfaceDescriptor(context: CapabilityRuntimeContext) -> CapabilityQuickSurfaceDescriptor? {
    guard isActive else { return nil }
    let status = homeSummaryBadge() ?? "8档难度 · 找出偷偷流泪的奶蛙"
    return CapabilityQuickSurfaceDescriptor(
      moduleId: descriptor.id,
      title: game.title,
      statusLine: status,
      iconKind: .arcadeGame,
      badgeCount: nil,
      hasHighlightDot: false,
      primaryRouteId: PetHubRouteId.miniGameHub,
      supportsQuickFlyout: true,
      quickActions: [
        CapabilityQuickAction(
          id: "game.play",
          title: "来一局",
          tooltip: "打开「寻找流泪的奶蛙」小游戏（8 档难度 + 可扩大巨幕画布）",
          isPrimary: true,
          dismissesQuickMenu: true
        ) {
          context.onExpandMainWindowToRoute?(PetHubRouteId.miniGameHub)
        },
      ]
    )
  }

  func makeQuickFlyoutView(
    context: CapabilityRuntimeContext,
    onDismissAll: @escaping @MainActor () -> Void,
    onInteract: @escaping @MainActor () -> Void
  ) -> AnyView? {
    guard isActive else { return nil }
    return AnyView(
      MiniGameQuickFlyoutView(
        module: self,
        theme: context.themeController,
        onLaunchRound: { difficulty, canvasSize in
          self.startRound(difficulty: difficulty, canvasSize: canvasSize)
          onDismissAll()
          context.onExpandMainWindowToRoute?(PetHubRouteId.miniGameHub)
        },
        onInteract: onInteract
      )
    )
  }

  func homeSummaryBadge() -> String? {
    guard stats.totalRescued > 0 else { return nil }
    let count = "已救出 \(stats.totalRescued) 只"
    guard let best = stats.bestTimesMs.values.min() else { return count }
    let time = String(format: "%.1fs", locale: Locale(identifier: "en_US_POSIX"), Double(best) / 1000)
    return "\(count) · 最快 \(time)"
  }

  func disabledDataHint() -> String? {
    if disabledHintCache.loaded { return disabledHintCache.value }
    let hint: String?
    if let count = readStats()?.totalRescued, count > 0 {
      hint = "本地保留 \(count) 次救援记录"
    } else {
      hint = nil
    }
    disabledHintCache = (true, hint)
    return hint
  }

  func setViewVisible(_ visible: Bool, now: Double = CACurrentMediaTime()) {
    let visible = visible && isActive
    guard isViewVisible != visible else { return }
    isViewVisible = visible
    reconcileVisibility(now: now)
    if visible {
      if !isSnapshot {
        runtimeContext?.onRequestMiniGameCanvasSize?(canvasSize.preferredWindowSize)
      }
    } else {
      loupeToggled = false
      runtimeContext?.floatingStage.dismissPrimaryBubble(owner: descriptor.id)
      runtimeContext?.onRequestMiniGameCanvasSize?(nil)
    }
  }

  func setSuspended(_ suspended: Bool, now: Double = CACurrentMediaTime()) {
    guard isSuspended != suspended else { return }
    isSuspended = suspended
    reconcileVisibility(now: now)
  }

  private func reconcileVisibility(now: Double) {
    if isAnimating {
      startClock(at: now)
      announceRoundIfNeeded()
    } else {
      pauseClock(at: now)
    }
    syncArbitration()
  }

  private func syncArbitration() {
    guard let context = runtimeContext else { return }
    let active = isAnimating && phase == .playing
    let ended = context.isMiniGameSessionActive && !active
    context.isMiniGameSessionActive = active
    if ended { context.notifyMiniGameRoundEnded() }
  }

  func setCanvasSize(_ next: CryingNaiwaCanvasSize, now: Double = CACurrentMediaTime()) {
    guard isActive, !isSnapshot else { return }
    guard next != canvasSize else { return }
    startRound(difficulty: difficulty, canvasSize: next, now: now)
  }

  func startRound(
    difficulty newDifficulty: CryingNaiwaDifficulty? = nil,
    canvasSize newCanvasSize: CryingNaiwaCanvasSize? = nil,
    now: Double = CACurrentMediaTime()
  ) {
    guard isActive, !isSnapshot else { return }
    if phase == .playing, announcedRound { streakCount = 0 }
    var shouldSave = false
    if let newDifficulty, newDifficulty != difficulty {
      difficulty = newDifficulty
      stats.lastDifficulty = newDifficulty
      shouldSave = true
    }
    if let newCanvasSize, newCanvasSize != canvasSize {
      canvasSize = newCanvasSize
      stats.lastCanvasSize = newCanvasSize
      shouldSave = true
      if isViewVisible {
        runtimeContext?.onRequestMiniGameCanvasSize?(newCanvasSize.preferredWindowSize)
      }
    }
    if shouldSave { saveStats() }
    if board == nil {
      difficulty = stats.lastDifficulty
      canvasSize = stats.lastCanvasSize
    }
    resetRound(
      board: CryingNaiwaEngine.generateBoard(difficulty: difficulty, canvasSize: canvasSize),
      now: now
    )
  }

  private func resetRound(board: CryingNaiwaBoard, now: Double) {
    pauseClock(at: now)
    self.board = board
    phase = .playing
    elapsedSeconds = 0
    accumulatedTime = 0
    mistakeCount = 0
    hintStage = 0
    hintTime = nil
    isHintUnlocked = false
    teaseOffer = nil
    teaseOfferCount = 0
    lastTeaseResolvedAt = nil
    mistakesAtLastTease = 0
    taps.removeAll()
    celebrationStart = nil
    isNewRecordThisRound = false
    announcedRound = false
    reconcileVisibility(now: now)
  }

  func prepareSnapshot(
    difficulty: CryingNaiwaDifficulty,
    canvasSize: CryingNaiwaCanvasSize = .standard,
    seed: UInt64,
    forceWon: Bool = false,
    forceTease: Bool = false
  ) {
    guard isActive else { return }
    snapshotDifficulty = difficulty
    snapshotCanvasSize = canvasSize
    snapshotSeed = seed
    snapshotForceWon = forceWon
    self.difficulty = difficulty
    self.canvasSize = canvasSize
    resetRound(
      board: CryingNaiwaEngine.generateBoard(difficulty: difficulty, canvasSize: canvasSize, seed: seed),
      now: CACurrentMediaTime()
    )
    elapsedSeconds = forceWon ? 8.4 : (forceTease ? 23.4 : 19.6)
    isHintUnlocked = !forceWon && elapsedSeconds >= 15
    streakCount = forceWon ? 3 : 0
    if forceWon {
      phase = .won
      isNewRecordThisRound = true
    } else if forceTease {
      teaseOfferCount = 1
      teaseOffer = TeaseOffer(
        attempt: 1,
        targetHintStage: 1,
        message: "这个人好菜呀…找半天了，要不要我帮你找找下？",
        acceptTitle: "帮我找找",
        declineTitle: "不用，我自己找"
      )
    }
  }

  func animationTime(at now: Double = CACurrentMediaTime()) -> Double {
    if isSnapshot { return 1.25 }
    return accumulatedTime + (resumedAt.map { max(0, now - $0) } ?? 0)
  }

  private func startClock(at now: Double) {
    guard clockTask == nil else { return }
    resumedAt = now
    clockTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
        guard let self else { break }
        self.advanceClock(now: CACurrentMediaTime())
      }
    }
  }

  private func pauseClock(at now: Double) {
    if resumedAt != nil {
      accumulatedTime = animationTime(at: now)
      if phase == .playing { elapsedSeconds = accumulatedTime }
    }
    resumedAt = nil
    clockTask?.cancel()
    clockTask = nil
  }

  func advanceClock(now: Double) {
    guard isAnimating else { return }
    let time = animationTime(at: now)
    if phase == .playing {
      let tenths = floor(time * 10) / 10
      if tenths != elapsedSeconds { elapsedSeconds = tenths }
      if !isHintUnlocked && (tenths >= 15 || mistakeCount >= 3) {
        isHintUnlocked = true
      }
      evaluateTeaseOfferIfNeeded(at: tenths)
      if taps.values.contains(where: { time - $0.time >= 0.85 }) {
        taps = taps.filter { time - $0.value.time < 0.85 }
      }
    } else if let celebrationStart, time - celebrationStart >= Self.celebrationDuration {
      phase = .won
      pauseClock(at: now)
    }
  }

  func tap(_ frog: CryingNaiwaFrog, now: Double = CACurrentMediaTime()) {
    guard isAnimating, phase == .playing, let board, board.frogs.indices.contains(frog.id),
          board.frogs[frog.id] == frog else { return }
    if frog.kind == .crying {
      finishRound(now: now)
      return
    }

    mistakeCount += 1
    if !isHintUnlocked && mistakeCount >= 3 {
      isHintUnlocked = true
    }
    let nowAnim = animationTime(at: now)
    let tags = ["不是我", "诶？", "别戳"]
    let tag = frog.kind.decoyTag ?? tags[(mistakeCount - 1) % tags.count]
    taps[frog.id] = Tap(frogID: frog.id, time: nowAnim, tag: tag)
    playAudio("boing")
    if frog.kind.decoyTag != nil { speak("decoy_hit") }
    evaluateTeaseOfferIfNeeded(at: nowAnim)
  }

  func useHint(now: Double = CACurrentMediaTime()) {
    guard isAnimating, canUseHint, let board else { return }
    teaseOffer = nil
    hintStage = min(Self.maxHintStage, hintStage + 1)
    let animNow = animationTime(at: now)
    hintTime = animNow
    lastTeaseResolvedAt = animNow
    mistakesAtLastTease = mistakeCount
    playAudio("teardrop")
    if hintStage == 1 {
      let direction = CryingNaiwaEngine.quadrantLabel(for: board.cryingFrog.center)
      speak("hint_quadrant", variables: ["direction": .string(direction)])
    } else if hintStage == 2 {
      speak("hint_narrow")
    } else {
      speak("tease_accept_spotlight")
    }
  }

  func acceptTeaseHelp(now: Double = CACurrentMediaTime()) {
    guard isAnimating, phase == .playing, teaseOffer != nil, let board else { return }
    teaseOffer = nil
    isHintUnlocked = true
    let animNow = animationTime(at: now)
    lastTeaseResolvedAt = animNow
    mistakesAtLastTease = mistakeCount
    if hintStage < Self.maxHintStage {
      hintStage += 1
    }
    hintTime = animNow
    playAudio("teardrop")
    if let context = runtimeContext, context.floatingStage.isActive, context.autonomyController?.isFocusProtectedNow != true {
      context.floatingStage.triggerPrimaryJellyImpulse(strength: 0.28)
    }
    switch hintStage {
    case 1:
      let direction = CryingNaiwaEngine.quadrantLabel(for: board.cryingFrog.center)
      speak("tease_accept_quadrant", variables: ["direction": .string(direction)])
    case 2:
      speak("tease_accept_narrow")
    default:
      speak("tease_accept_spotlight")
    }
  }

  func declineTeaseHelp(now: Double = CACurrentMediaTime()) {
    guard isAnimating, phase == .playing, teaseOffer != nil else { return }
    teaseOffer = nil
    lastTeaseResolvedAt = animationTime(at: now)
    mistakesAtLastTease = mistakeCount
    playAudio("boing")
    if let context = runtimeContext, context.floatingStage.isActive, context.autonomyController?.isFocusProtectedNow != true {
      context.floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
    }
    speak("tease_decline")
  }

  private func evaluateTeaseOfferIfNeeded(at elapsed: Double) {
    guard isAnimating, phase == .playing, teaseOffer == nil else { return }

    let shouldTrigger: Bool
    if teaseOfferCount == 0 {
      shouldTrigger = elapsed >= Self.firstTeaseElapsedThreshold
        || (mistakeCount >= Self.firstTeaseMistakeThreshold && elapsed >= Self.firstTeaseMistakeMinElapsed)
    } else if let resolvedAt = lastTeaseResolvedAt {
      let sinceResolved = elapsed - resolvedAt
      let extraMistakes = mistakeCount - mistakesAtLastTease
      let cooldown: Double
      switch teaseOfferCount {
      case 1: cooldown = Self.secondTeaseCooldownSeconds
      case 2: cooldown = Self.thirdTeaseCooldownSeconds
      default: cooldown = Self.recurringTeaseCooldownSeconds
      }
      shouldTrigger = sinceResolved >= cooldown
        || (hintStage < Self.maxHintStage && extraMistakes >= Self.teaseMistakeFastTrackDelta && sinceResolved >= Self.teaseMistakeFastTrackMinWait)
    } else {
      shouldTrigger = false
    }
    guard shouldTrigger else { return }

    teaseOfferCount += 1
    let nextStage = min(Self.maxHintStage, hintStage + 1)
    let dialogueKey: String
    let fallbackText: String
    let acceptTitle: String
    let declineTitle: String
    switch teaseOfferCount {
    case 1:
      if nextStage == 1 {
        dialogueKey = "tease_offer_first"
        fallbackText = "这个人好菜呀…找半天了，要不要我帮你找找下？"
        acceptTitle = "帮我找找"
      } else if nextStage == 2 {
        dialogueKey = "tease_offer_narrow"
        fallbackText = "给过方位还找不到呀…好菜哦，要不要我帮你把范围缩小一圈？"
        acceptTitle = "缩小范围"
      } else {
        dialogueKey = "tease_offer_spotlight"
        fallbackText = "给过方位还找不到呀…好菜哦，要不要我直接给你圈出来？"
        acceptTitle = "直接圈出来"
      }
      declineTitle = "不用，我自己找"
    case 2:
      if nextStage <= 2 {
        dialogueKey = "tease_offer_narrow"
        fallbackText = "给过机会还找不到呀…好菜哦，要不要我帮你把范围缩小一圈？"
        acceptTitle = nextStage == 1 ? "帮我找找" : "缩小范围"
      } else {
        dialogueKey = "tease_offer_spotlight"
        fallbackText = "还是没找到呀…要不要我直接把流泪奶蛙给你圈出来？"
        acceptTitle = "直接圈出来"
      }
      declineTitle = "我马上找到了"
    case 3:
      dialogueKey = "tease_offer_second"
      fallbackText = "好吧不笑你了…它藏得确实有点刁钻，要不要我直接给你圈出来？"
      acceptTitle = nextStage >= Self.maxHintStage ? "直接圈出来" : "缩小范围"
      declineTitle = "再给我十秒"
    default:
      dialogueKey = "tease_offer_recurring"
      fallbackText = "我蹲边上腿都快麻啦…真的不要我再指一下下吗？"
      acceptTitle = hintStage >= Self.maxHintStage ? "再亮一次光圈" : (nextStage >= Self.maxHintStage ? "直接圈出来" : "帮我缩小范围")
      declineTitle = "我自己来"
    }

    let resolvedLine = resolveDialogue(dialogueKey) ?? fallbackText
    teaseOffer = TeaseOffer(
      attempt: teaseOfferCount,
      targetHintStage: nextStage,
      message: resolvedLine,
      acceptTitle: acceptTitle,
      declineTitle: declineTitle
    )
    playAudio("boing")
    if let context = runtimeContext, !isSnapshot {
      let hostFrame = context.hostWindowProvider?()?.frame
      let avoidRect = cryingFrogAvoidanceScreenRect(windowFrame: hostFrame)
      let poseIntent = Self.tauntPoseIntent(forAttempt: teaseOfferCount)
      if let hostFrame {
        context.autonomyController?.hopNearMiniGameWindow(
          windowFrame: hostFrame,
          avoidingScreenRect: avoidRect,
          tauntPoseIntent: poseIntent,
          tauntLine: resolvedLine,
          source: "寻蛙围观吐槽"
        )
      } else if context.floatingStage.isActive, context.autonomyController?.isFocusProtectedNow != true {
        context.floatingStage.triggerPrimaryJellyImpulse(strength: 0.30)
        if PetChoiceBubbleController.shared.activeCardKind == .none {
          context.floatingStage.showPrimaryBubble(resolvedLine, owner: descriptor.id)
        }
      }
    }
  }

  private func resolveDialogue(_ key: String, variables: [String: JSONValue] = [:]) -> String? {
    guard let packs = runtimeContext?.kernel.packRegistry else { return nil }
    return packs.dialogueProvider.resolveText(
      forKey: "game.crying_naiwa.\(key)",
      variables: variables,
      catalog: packs.dialogueCatalog
    )
  }

  private func finishRound(now: Double) {
    let context = runtimeContext
    elapsedSeconds = animationTime(at: now)
    celebrationStart = elapsedSeconds
    phase = .celebrating
    teaseOffer = nil
    taps.removeAll()
    syncArbitration()

    streakCount += 1
    isNewRecordThisRound = stats.recordRescue(
      milliseconds: Int((elapsedSeconds * 1000).rounded()),
      streak: streakCount,
      difficulty: difficulty,
      canvasSize: canvasSize
    )
    saveStats()
    playAudio("found")
    let streak = streakCount >= 3
    let celebrationKey = streak ? "found_streak" : (elapsedSeconds < 6 ? "found_fast" : "found_normal")
    let celebrationLine = resolveDialogue(celebrationKey, variables: ["streak": .number(Double(streakCount))])
    speak(celebrationKey, variables: ["streak": .number(Double(streakCount))], isCelebration: true)
    if let context, !context.blocksPluginFeedback,
       PetChoiceBubbleController.shared.activeCardKind == .none,
       let autonomy = context.autonomyController, autonomy.canPlayPluginFeedbackAnimation() {
      if context.floatingStage.isActive { context.floatingStage.triggerCelebrationSparks() }
      else if context.parasiteStage.isActive { context.parasiteStage.primaryActorPanel?.triggerCelebrationSparks() }
      let formId = context.kernel.stateStore.profile.activeFormId
      let preferred: String
      let fallbackIntent: String
      let isHighChallenge = (difficulty == .hell || difficulty == .abyss || difficulty == .purgatory || difficulty == .eagleEye || canvasSize == .giant)
      if isNewRecordThisRound && BasicDanceCatalog.isPlayable("dance.mvp", in: context.kernel.packRegistry, formId: formId) {
        preferred = "dance.mvp"
        fallbackIntent = "emotion.laugh"
      } else if streak && BasicDanceCatalog.isPlayable("dance.victory", in: context.kernel.packRegistry, formId: formId) {
        preferred = "dance.victory"
        fallbackIntent = "emotion.laugh"
      } else if isHighChallenge && NaiwaExpansionPoseCatalog.isPlayable(NaiwaExpansionPoseCatalog.greenGloves, in: context.kernel.packRegistry, formId: formId) {
        preferred = NaiwaExpansionPoseCatalog.greenGloves
        fallbackIntent = "emotion.happy"
      } else {
        preferred = streak ? "plugin.game.streak" : "plugin.game.found"
        fallbackIntent = "emotion.happy"
      }
      let intent = context.kernel.packRegistry.preferredIntent(
        preferred, fallback: fallbackIntent, formId: formId
      )
      autonomy.playPluginOneShotFeedback(
        intent,
        source: "寻蛙小游戏",
        preludeBubble: celebrationLine,
        suppressThought: true
      )
    }
    let awardedXP = (Double(difficulty.xpReward) * canvasSize.xpBonusMultiplier).rounded()
    context?.awardGrowthXP(xp: awardedXP, metricKey: "minigame_crying_naiwa", metricDelta: 1)
  }

  private func announceRoundIfNeeded() {
    guard phase == .playing, !announcedRound else { return }
    announcedRound = true
    speak("start")
  }

  private func speak(_ key: String, variables: [String: JSONValue] = [:], isCelebration: Bool = false) {
    guard let context = runtimeContext, PetChoiceBubbleController.shared.activeCardKind == .none,
          context.autonomyController?.isFocusProtectedNow != true,
          !isCelebration || !context.blocksPluginFeedback else { return }
    let packs = context.kernel.packRegistry
    if let line = packs.dialogueProvider.resolveText(forKey: "game.crying_naiwa.\(key)", variables: variables,
                                                   catalog: packs.dialogueCatalog) {
      context.floatingStage.showPrimaryBubble(line, owner: descriptor.id)
    }
  }

  private func playAudio(_ key: String) {
    NativeAudioPlayer.shared.playPluginAudio(owner: descriptor.id, cueKey: key)
  }

  private func readStats() -> CryingNaiwaStats? {
    guard let statsURL, let data = try? Data(contentsOf: statsURL) else { return nil }
    return try? JSONDecoder().decode(CryingNaiwaStats.self, from: data)
  }

  private func saveStats() {
    guard let context = runtimeContext, let statsURL else { return }
    _ = context.dataDirectory(for: descriptor.id)
    do {
      try JSONEncoder().encode(stats).write(to: statsURL, options: .atomic)
    } catch {
      context.onShowToast?("寻蛙记录暂时无法保存")
    }
  }
}

extension MiniGameCapabilityModule: WindowPresentationCapability, SystemLifecycleObservingCapability {
  var windowRoute: String { PetHubRouteId.miniGameHub }
  var routeAlias: String { "game" }
  var windowLayout: CapabilityWindowLayout { .canvas }
  var supportsDesktopQuickAdd: Bool { false }
  var acceptsExternalDrop: Bool { false }

  func windowPresentationChanged(visible: Bool, frame: NSRect?) { setViewVisible(visible) }

  func handleLifecycle(_ event: CapabilityLifecycleEvent) {
    if let paused = suspension.update(event), event != .willUnload { setSuspended(paused) }
  }
}
