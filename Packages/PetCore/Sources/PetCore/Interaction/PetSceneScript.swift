import Foundation

// MARK: - Layer 4: Declarative Data-Driven Scene Script Contract

/// Playback lifecycle class for a state in the scene registry.
public enum ScenePlaybackKind: Equatable, Sendable {
  /// Hub resting state (`idle.front`) — infinitely live, 0ms reactive.
  case hubIdle
  /// Authored finite performance that automatically settles back to `idle.front` when its final frame completes.
  case oneShot
  /// Sustained looping state that holds for a duration (or until explicit transition/timeout) and exits cleanly via Exit clip.
  case sustained(defaultHoldMinSeconds: Int, defaultHoldMaxSeconds: Int, manualHoldSeconds: Int)
  /// P0 midair / gravity / landing physical transient.
  case physicalMidair
}

/// Visual tone for bubbles emitted by declarative scripts (mapped by App layer to Clay speech/spark/thought bubbles).
public enum SceneBubbleTone: String, Equatable, Sendable {
  case speech
  case spark
  case thought
}

/// Declarative bounded in-state tactile response (replaces all hardcoded per-state counters!).
public struct SceneTactileReactionSpec: Equatable, Sendable {
  public let jellyStrength: Double
  public let bubbleTone: SceneBubbleTone
  public let lines: [String]
  public let dialogueKey: String?
  /// Optional cap on how many full narrative reactions occur per visit to this state (`nil` = unlimited, throttled by `cooldownMs`).
  public let maxResponses: Int?
  /// Optional final convergent line emitted once when `maxResponses` is reached (subsequent inputs become silent soft-clay jelly).
  public let capLine: String?
  public let cooldownMs: Int64
  public let holdExtensionSeconds: Int
  public let maxHoldSeconds: Int
  public let energyDelta: Double
  public let moodDelta: Double
  public let affectionDelta: Double
  /// Whether this poke still feeds `InteractionStimulusField.agitation` and can overflow into `emotion.grievance` on peak.
  public let allowsAgitationOverflowToGrievance: Bool
  /// Optional in-place spark line used when agitation peaks inside a state that does NOT leave its posture (e.g. `sit.ledge`).
  public let inPlaceAgitationPeakLine: String?

  public init(
    jellyStrength: Double = 0.28,
    bubbleTone: SceneBubbleTone = .speech,
    lines: [String],
    dialogueKey: String? = nil,
    maxResponses: Int? = nil,
    capLine: String? = nil,
    cooldownMs: Int64 = 950,
    holdExtensionSeconds: Int = 0,
    maxHoldSeconds: Int = 36,
    energyDelta: Double = 0,
    moodDelta: Double = 0,
    affectionDelta: Double = 0,
    allowsAgitationOverflowToGrievance: Bool = false,
    inPlaceAgitationPeakLine: String? = nil
  ) {
    self.jellyStrength = jellyStrength
    self.bubbleTone = bubbleTone
    self.lines = lines
    self.dialogueKey = dialogueKey
    self.maxResponses = maxResponses
    self.capLine = capLine
    self.cooldownMs = cooldownMs
    self.holdExtensionSeconds = holdExtensionSeconds
    self.maxHoldSeconds = maxHoldSeconds
    self.energyDelta = energyDelta
    self.moodDelta = moodDelta
    self.affectionDelta = affectionDelta
    self.allowsAgitationOverflowToGrievance = allowsAgitationOverflowToGrievance
    self.inPlaceAgitationPeakLine = inPlaceAgitationPeakLine
  }
}

/// Declarative state transition triggered by a physical gesture or explicit QBE option.
public struct SceneTransitionOutcomeSpec: Equatable, Sendable {
  public let targetIntent: String
  public let reason: String
  public let jellyStrength: Double
  public let energyDelta: Double
  public let moodDelta: Double
  public let affectionDelta: Double
  public let bubbleTone: SceneBubbleTone
  public let entryLine: String
  public let followUpLine: String?
  public let followUpDelaySeconds: Double
  public let workingMemoryKind: String?
  public let workingMemoryTitle: String?
  public let workingMemoryDetail: String?
  public let workingMemoryTTL: Double
  /// Optional agitation suppression cooldown applied upon executing this transition (e.g. after grievance forgiveness).
  public let agitationCooldownMs: Int64
  /// Whether the target transition should arm the tsundere head-pet beat choreography (`t_idle_to_headpet` -> `f105..f345`).
  public let armsHeadPetChoreography: Bool

  public init(
    targetIntent: String,
    reason: String,
    jellyStrength: Double = 0.24,
    energyDelta: Double = 0,
    moodDelta: Double = 0,
    affectionDelta: Double = 0,
    bubbleTone: SceneBubbleTone = .speech,
    entryLine: String,
    followUpLine: String? = nil,
    followUpDelaySeconds: Double = 0,
    workingMemoryKind: String? = nil,
    workingMemoryTitle: String? = nil,
    workingMemoryDetail: String? = nil,
    workingMemoryTTL: Double = 35,
    agitationCooldownMs: Int64 = 0,
    armsHeadPetChoreography: Bool = false
  ) {
    self.targetIntent = targetIntent
    self.reason = reason
    self.jellyStrength = jellyStrength
    self.energyDelta = energyDelta
    self.moodDelta = moodDelta
    self.affectionDelta = affectionDelta
    self.bubbleTone = bubbleTone
    self.entryLine = entryLine
    self.followUpLine = followUpLine
    self.followUpDelaySeconds = followUpDelaySeconds
    self.workingMemoryKind = workingMemoryKind
    self.workingMemoryTitle = workingMemoryTitle
    self.workingMemoryDetail = workingMemoryDetail
    self.workingMemoryTTL = workingMemoryTTL
    self.agitationCooldownMs = agitationCooldownMs
    self.armsHeadPetChoreography = armsHeadPetChoreography
  }
}

/// Declarative bounded choreography extension (e.g., rubbing during head-pet dodge freeze).
public struct SceneChoreographyExtendSpec: Equatable, Sendable {
  public let extraHoldSeconds: Double
  public let maxExtensions: Int
  public let cooldownMs: Int64
  public let jellyStrength: Double
  public let firstLine: String
  public let meltLine: String
  public let fallbackWarmthMeltIntent: String
  public let fallbackWarmthMeltLine: String

  public init(
    extraHoldSeconds: Double = 0.95,
    maxExtensions: Int = 2,
    cooldownMs: Int64 = 550,
    jellyStrength: Double = 0.28,
    firstLine: String = "还摸！说了不给摸嘛！",
    meltLine: String = "哼…那、那只准轻轻摸一下哦…",
    fallbackWarmthMeltIntent: String = "emotion.laugh",
    fallbackWarmthMeltLine: String = "哈哈哈哈好痒被你揉破防啦！"
  ) {
    self.extraHoldSeconds = extraHoldSeconds
    self.maxExtensions = maxExtensions
    self.cooldownMs = cooldownMs
    self.jellyStrength = jellyStrength
    self.firstLine = firstLine
    self.meltLine = meltLine
    self.fallbackWarmthMeltIntent = fallbackWarmthMeltIntent
    self.fallbackWarmthMeltLine = fallbackWarmthMeltLine
  }
}

/// Declarative policy defining how a state reacts to `.poke` or `.petRub` when no QBE card is open.
public enum SceneInputPolicy: Equatable, Sendable {
  /// Hub resting state: driven purely by continuous Layer 2 stimulus curves (`agitation` / `sootheWarmth`).
  case stimulusDriven
  /// Bounded in-state soft-clay tactile response + throttled narrative line.
  case tactileReaction(SceneTactileReactionSpec)
  /// Direct transition to a target intent (e.g. PetRub in grievance -> cold-face forgive).
  case transition(SceneTransitionOutcomeSpec)
  /// Opens the state's declarative QBE card (e.g. Poke while `sleep.prone` -> caught-napping fork).
  case openQBE(sceneKey: String, jellyStrength: Double, suppressedFallbackThought: String)
  /// Extends active beat choreography (or melts to laugh on sustained warmth when not in choreography).
  case extendChoreography(SceneChoreographyExtendSpec)
  /// Ignore gesture cleanly (e.g. P0 midair).
  case ignore
}

/// When a sustained state's declarative QBE card should surface.
public enum SceneQBETrigger: Equatable, Sendable {
  /// Automatically surface after remaining steadily in the sustained state for `seconds`.
  case afterDelay(seconds: Double)
  /// Surface explicitly when the user pokes Naiwa in this sustained state.
  case onDirectPoke
}

/// Outcome executed when the user explicitly clicks a QBE pill option.
public enum SceneQBEOutcome: Equatable, Sendable {
  case transition(SceneTransitionOutcomeSpec)
  case stayWithReaction(
    jellyStrength: Double,
    holdExtensionSeconds: Int,
    maxHoldSeconds: Int,
    moodDelta: Double,
    affectionDelta: Double,
    bubbleTone: SceneBubbleTone,
    line: String
  )
}

/// One explicit option pill on a Pure-Clay QBE card.
public struct SceneQBEOptionSpec: Equatable, Sendable, Identifiable {
  public let id: String
  public let label: String
  public let isPrimary: Bool
  public let outcome: SceneQBEOutcome

  public init(id: String, label: String, isPrimary: Bool = false, outcome: SceneQBEOutcome) {
    self.id = id
    self.label = label
    self.isPrimary = isPrimary
    self.outcome = outcome
  }
}

/// Declarative QBE card contract (Axiom 2: ONLY for sustained story-fork states, with honest default trajectory hint).
public struct SceneQBEPolicy: Equatable, Sendable {
  public let sceneKey: String
  public let trigger: SceneQBETrigger
  public let promptText: String
  /// Explicitly communicates what happens if the user does NOT click before the bar drains.
  public let defaultTrajectoryHint: String
  public let options: [SceneQBEOptionSpec]
  public let durationSeconds: Double
  public let timeoutAuditSummary: String

  public init(
    sceneKey: String,
    trigger: SceneQBETrigger,
    promptText: String,
    defaultTrajectoryHint: String,
    options: [SceneQBEOptionSpec],
    durationSeconds: Double,
    timeoutAuditSummary: String
  ) {
    self.sceneKey = sceneKey
    self.trigger = trigger
    self.promptText = promptText
    self.defaultTrajectoryHint = defaultTrajectoryHint
    self.options = Array(options.prefix(2))
    self.durationSeconds = max(2.5, min(10.0, durationSeconds))
    self.timeoutAuditSummary = timeoutAuditSummary
  }

  public func option(id: String) -> SceneQBEOptionSpec? {
    options.first(where: { $0.id == id })
  }
}

/// Declarative natural-completion / hold-timeout settlement contract.
public struct SceneNaturalExitPolicy: Equatable, Sendable {
  public let workingMemoryKind: String?
  public let workingMemoryTitle: String?
  public let workingMemoryDetail: String?
  public let workingMemoryTTL: Double
  public let energyDelta: Double
  public let bubbleTone: SceneBubbleTone?
  public let settleLines: [String]
  public let suppressesAgitationCooldownMs: Int64

  public init(
    workingMemoryKind: String? = nil,
    workingMemoryTitle: String? = nil,
    workingMemoryDetail: String? = nil,
    workingMemoryTTL: Double = 40,
    energyDelta: Double = 0,
    bubbleTone: SceneBubbleTone? = nil,
    settleLines: [String] = [],
    suppressesAgitationCooldownMs: Int64 = 0
  ) {
    self.workingMemoryKind = workingMemoryKind
    self.workingMemoryTitle = workingMemoryTitle
    self.workingMemoryDetail = workingMemoryDetail
    self.workingMemoryTTL = workingMemoryTTL
    self.energyDelta = energyDelta
    self.bubbleTone = bubbleTone
    self.settleLines = settleLines
    self.suppressesAgitationCooldownMs = suppressesAgitationCooldownMs
  }
}

/// Declarative data-driven script defining every interaction & lifecycle rule for a single pet state.
public struct PetSceneScript: Equatable, Sendable {
  public let intentId: String
  public let displayName: String
  public let playbackKind: ScenePlaybackKind
  public let pokePolicy: SceneInputPolicy
  public let petRubPolicy: SceneInputPolicy
  public let qbePolicy: SceneQBEPolicy?
  public let naturalExitPolicy: SceneNaturalExitPolicy

  public init(
    intentId: String,
    displayName: String,
    playbackKind: ScenePlaybackKind,
    pokePolicy: SceneInputPolicy,
    petRubPolicy: SceneInputPolicy,
    qbePolicy: SceneQBEPolicy? = nil,
    naturalExitPolicy: SceneNaturalExitPolicy = SceneNaturalExitPolicy()
  ) {
    self.intentId = intentId
    self.displayName = displayName
    self.playbackKind = playbackKind
    self.pokePolicy = pokePolicy
    self.petRubPolicy = petRubPolicy
    self.qbePolicy = qbePolicy
    self.naturalExitPolicy = naturalExitPolicy
  }

  public var isOneShot: Bool {
    if case .oneShot = playbackKind { return true }
    return false
  }
}

/// Data-driven registry holding declarative `PetSceneScript`s for the entire Pure 60fps Living Pool
/// plus a safe default fallback for any legacy/preview state.
public struct PetSceneScriptRegistry: Equatable, Sendable {
  public private(set) var scripts: [String: PetSceneScript]
  public let fallbackScript: PetSceneScript
  private var baseScripts: [String: PetSceneScript]
  private var pluginScriptsByOwner: [String: [PetSceneScript]] = [:]

  public init(scripts: [PetSceneScript], fallbackScript: PetSceneScript = Self.defaultFallbackScript) {
    var map: [String: PetSceneScript] = [:]
    for script in scripts {
      map[script.intentId] = script
    }
    self.scripts = map
    self.baseScripts = map
    self.fallbackScript = fallbackScript
  }

  public func script(for intentId: String) -> PetSceneScript {
    scripts[intentId] ?? PetSceneScript(
      intentId: intentId,
      displayName: intentId,
      playbackKind: fallbackScript.playbackKind,
      pokePolicy: fallbackScript.pokePolicy,
      petRubPolicy: fallbackScript.petRubPolicy,
      qbePolicy: nil,
      naturalExitPolicy: fallbackScript.naturalExitPolicy
    )
  }

  public mutating func register(_ script: PetSceneScript) {
    baseScripts[script.intentId] = script
    rebuildScripts()
  }

  public mutating func register(_ scripts: [PetSceneScript], owner: String) {
    pluginScriptsByOwner[owner] = scripts
    rebuildScripts()
  }

  public mutating func unregisterScripts(owner: String) {
    guard pluginScriptsByOwner.removeValue(forKey: owner) != nil else { return }
    rebuildScripts()
  }

  public func hasRegisteredScript(for intentId: String) -> Bool {
    scripts[intentId] != nil
  }

  public func ownedIntentIds(owner: String) -> Set<String> {
    Set((pluginScriptsByOwner[owner] ?? []).map(\.intentId))
  }

  private mutating func rebuildScripts() {
    scripts = baseScripts
    for owner in pluginScriptsByOwner.keys.sorted() {
      for script in pluginScriptsByOwner[owner] ?? [] {
        scripts[script.intentId] = script
      }
    }
  }

  public static let defaultFallbackScript = PetSceneScript(
    intentId: "_fallback",
    displayName: "默认状态",
    playbackKind: .sustained(defaultHoldMinSeconds: 8, defaultHoldMaxSeconds: 12, manualHoldSeconds: 0),
    pokePolicy: .tactileReaction(SceneTactileReactionSpec(
      jellyStrength: 0.28,
      bubbleTone: .speech,
      lines: ["嗯？怎么戳我呀～", "在呢在呢～"],
      cooldownMs: 850,
      moodDelta: 2,
      affectionDelta: 1,
      allowsAgitationOverflowToGrievance: false
    )),
    petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
      jellyStrength: 0.24,
      bubbleTone: .speech,
      lines: ["呼…顺毛好舒服…"],
      cooldownMs: 1_400,
      moodDelta: 4,
      affectionDelta: 2
    )),
    qbePolicy: nil
  )

  /// Authoritative Adult Naiwa Pure 60fps Living Pool (all 8 pure states + P0 physical states)
  /// migrated cleanly onto the 3-gesture + single-source QBE architecture.
  public static let adultNaiwaPurePool = PetSceneScriptRegistry(scripts: [
    // B0 · idle.front (Natural Living Idle Hub)
    PetSceneScript(
      intentId: "idle.front",
      displayName: "松弛待机",
      playbackKind: .hubIdle,
      pokePolicy: .stimulusDriven,
      petRubPolicy: .stimulusDriven,
      qbePolicy: nil
    ),

    // B1 · emotion.happy (Warm Smile & Tsundere Head-Pet Dodge — ZERO QBE spam per Axiom 2!)
    PetSceneScript(
      intentId: "emotion.happy",
      displayName: "开心微笑",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.30,
        bubbleTone: .speech,
        lines: ["诶呀圆肚皮软绵绵的！", "嘿嘿，轻轻戳一下算陪工补贴哦～", "再戳我要记小本本啦…"],
        maxResponses: nil,
        capLine: nil,
        cooldownMs: 850,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .extendChoreography(SceneChoreographyExtendSpec(
        extraHoldSeconds: 0.95,
        maxExtensions: 2,
        cooldownMs: 550,
        jellyStrength: 0.30,
        firstLine: "还摸！说了不给摸嘛！",
        meltLine: "哼…那、那只准轻轻摸一下哦…",
        fallbackWarmthMeltIntent: "emotion.laugh",
        fallbackWarmthMeltLine: "哈哈哈哈好痒被你揉破防啦！"
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_joy",
        workingMemoryTitle: "刚开心笑过",
        workingMemoryDetail: "40 秒冷却，保持克制留白",
        workingMemoryTTL: 40,
        bubbleTone: .thought,
        settleLines: [
          "嘿嘿，心里还是暖呼呼的…",
          "嘴角总算收回来了，继续陪着你～",
          "刚才那一瞬间真开心呀…",
        ]
      )
    ),

    // B2 · emotion.laugh (Uninhibited Belly Laugh — ZERO QBE spam & NEVER self-aborts on trailing PetRub!)
    PetSceneScript(
      intentId: "emotion.laugh",
      displayName: "大笑打滚",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.38,
        bubbleTone: .spark,
        lines: ["救命肚皮要笑抽筋了哈哈哈！", "别戳啦哈哈哈哈气都要喘不上了！"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 950,
        moodDelta: 4,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.34,
        bubbleTone: .spark,
        lines: ["哈哈哈哈别再挠痒啦笑不动了！", "救命越揉越痒哈哈哈哈！"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 950,
        moodDelta: 3,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_joy",
        workingMemoryTitle: "刚开心笑过",
        workingMemoryDetail: "40 秒冷却，保持克制留白",
        workingMemoryTTL: 40,
        bubbleTone: .thought,
        settleLines: [
          "呼——笑得圆肚皮有点酸，太值了！",
          "咳咳…淡人形象紧急修复中…",
          "哈哈哈差点笑岔气，歇两秒歇两秒…",
        ]
      )
    ),

    // N4 · emotion.grievance (Sustained Story Fork #1: Sulky Belly Hug + Mingpai QBE + PetRub Soothe Forgive)
    PetSceneScript(
      intentId: "emotion.grievance",
      displayName: "委屈抱肚",
      playbackKind: .sustained(defaultHoldMinSeconds: 18, defaultHoldMaxSeconds: 25, manualHoldSeconds: 22),
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.34,
        bubbleTone: .spark,
        lines: ["听到了但没完全进脑子…再戳直接退化成单细胞！", "还在戳！圆肚皮真的要气扁了…"],
        maxResponses: 2,
        capLine: "不动了，已彻底摆烂成一颗静音芒果球…",
        cooldownMs: 950,
        holdExtensionSeconds: 6,
        maxHoldSeconds: 36,
        moodDelta: -2,
        affectionDelta: 0,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .transition(SceneTransitionOutcomeSpec(
        targetIntent: "idle.front",
        reason: "来回顺毛哄好",
        jellyStrength: 0.22,
        moodDelta: 12,
        affectionDelta: 4,
        bubbleTone: .speech,
        entryLine: "……突然哄我干嘛",
        followUpLine: "深刻反省了三秒，行吧原谅你（下次还敢）",
        followUpDelaySeconds: 2.4,
        workingMemoryKind: "recent_grievance",
        workingMemoryTitle: "刚被哄好原谅你了",
        workingMemoryDetail: "4 分钟冷却，心情 +12 / 亲密 +4",
        workingMemoryTTL: 240,
        agitationCooldownMs: 240_000
      )),
      qbePolicy: SceneQBEPolicy(
        sceneKey: "emotion.grievance",
        trigger: .afterDelay(seconds: 4.5),
        promptText: "（偷瞄）…居然还不来哄我吗…",
        defaultTrajectoryHint: "不点将默认自己慢慢哄好",
        options: [
          SceneQBEOptionSpec(
            id: "forgive",
            label: "顺毛哄哄",
            isPrimary: true,
            outcome: .transition(SceneTransitionOutcomeSpec(
              targetIntent: "idle.front",
              reason: "QBE顺毛哄哄",
              jellyStrength: 0.22,
              moodDelta: 12,
              affectionDelta: 4,
              bubbleTone: .speech,
              entryLine: "……突然哄我干嘛",
              followUpLine: "深刻反省了三秒，行吧原谅你（下次还敢）",
              followUpDelaySeconds: 2.4,
              workingMemoryKind: "recent_grievance",
              workingMemoryTitle: "刚被哄好原谅你了",
              workingMemoryDetail: "4 分钟冷却，心情 +12 / 亲密 +4",
              workingMemoryTTL: 240,
              agitationCooldownMs: 240_000
            ))
          ),
          SceneQBEOptionSpec(
            id: "repoke",
            label: "再逗一下",
            isPrimary: false,
            outcome: .stayWithReaction(
              jellyStrength: 0.34,
              holdExtensionSeconds: 6,
              maxHoldSeconds: 36,
              moodDelta: -2,
              affectionDelta: 0,
              bubbleTone: .spark,
              line: "听到了但没完全进脑子…再戳直接退化成单细胞！"
            )
          ),
        ],
        durationSeconds: 6.5,
        timeoutAuditSummary: "未点击委屈 QBE，按默认走势继续抱肚直至自己哄好"
      ),
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_grievance",
        workingMemoryTitle: "刚自己哄好不内耗",
        workingMemoryDetail: "4 分钟冷却，保持淡人松弛感",
        workingMemoryTTL: 240,
        bubbleTone: .thought,
        settleLines: ["算了，淡人自己哄自己，从不内耗…"],
        suppressesAgitationCooldownMs: 240_000
      )
    ),

    // N3 · sleep.prone (Sustained Story Fork #2: Seated Floor Doze + Poke Caught-Napping QBE + PetRub Deeper Sleep!)
    PetSceneScript(
      intentId: "sleep.prone",
      displayName: "坐地打盹",
      playbackKind: .sustained(defaultHoldMinSeconds: 45, defaultHoldMaxSeconds: 90, manualHoldSeconds: 60),
      pokePolicy: .openQBE(
        sceneKey: "sleep.prone.peek",
        jellyStrength: 0.22,
        suppressedFallbackThought: "唔…没睡，在闭目思考人生…"
      ),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.14,
        bubbleTone: .thought,
        lines: ["zZ…被顺毛好舒服，睡得更香了…", "呼噜…轻点摸，正梦到燕麦小饼干呢…"],
        maxResponses: nil,
        capLine: nil,
        cooldownMs: 3_000,
        energyDelta: 2,
        moodDelta: 3,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: SceneQBEPolicy(
        sceneKey: "sleep.prone.peek",
        trigger: .onDirectPoke,
        promptText: "唔…没睡，在闭目思考人生…",
        defaultTrajectoryHint: "不点将默认不吵他，继续安心打盹",
        options: [
          SceneQBEOptionSpec(
            id: "catch_awake",
            label: "当场抓包！",
            isPrimary: true,
            outcome: .transition(SceneTransitionOutcomeSpec(
              targetIntent: "idle.front",
              reason: "QBE当场抓包",
              jellyStrength: 0.36,
              moodDelta: 0,
              affectionDelta: 1,
              bubbleTone: .spark,
              entryLine: "！！我没睡！",
              followUpLine: "刚才是在深度闭目复盘，你看我眼睛睁这么大…",
              followUpDelaySeconds: 1.6,
              workingMemoryKind: "recent_sleep",
              workingMemoryTitle: "打盹被当场抓包",
              workingMemoryDetail: "50 秒内强装清醒不敢再睡",
              workingMemoryTTL: 50
            ))
          ),
          SceneQBEOptionSpec(
            id: "leave_sleeping",
            label: "算了不吵他",
            isPrimary: false,
            outcome: .stayWithReaction(
              jellyStrength: 0.12,
              holdExtensionSeconds: 0,
              maxHoldSeconds: 300,
              moodDelta: 2,
              affectionDelta: 2,
              bubbleTone: .thought,
              line: "zZ…算你有良心…"
            )
          ),
        ],
        durationSeconds: 6.0,
        timeoutAuditSummary: "未点击抓包 QBE，按默认走势继续安心打盹"
      ),
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_sleep",
        workingMemoryTitle: "刚自然小眯醒来",
        workingMemoryDetail: "50 秒冷却，电量恢复 30%",
        workingMemoryTTL: 50,
        energyDelta: 25,
        bubbleTone: .thought,
        settleLines: ["呼…小眯了一会儿，电量恢复 30%"]
      )
    ),

    // T1 · sit.ledge (Window Ledge Chin-Rest Sitting — stays safely seated on both Poke & PetRub!)
    PetSceneScript(
      intentId: "sit.ledge",
      displayName: "窗沿坐姿",
      playbackKind: .sustained(defaultHoldMinSeconds: 18, defaultHoldMaxSeconds: 24, manualHoldSeconds: 0),
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.28,
        bubbleTone: .speech,
        lines: ["嗯…我在窗沿乖乖陪着你呢", "脚丫晃得好舒服，先不下去", "轻点戳呀，差点晃下去…", "放心忙你的，我乖乖坐着"],
        maxResponses: nil,
        capLine: nil,
        cooldownMs: 850,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false,
        inPlaceAgitationPeakLine: "呜…别戳啦，再戳要滑下窗沿了…"
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.22,
        bubbleTone: .speech,
        lines: ["呼…窗沿吹风加顺毛，太舒服了…", "哼，坐高高被摸头也还行吧…"],
        maxResponses: nil,
        capLine: nil,
        cooldownMs: 2_200,
        moodDelta: 5,
        affectionDelta: 3
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_sit_ledge",
        workingMemoryTitle: "刚在窗沿托腮发过呆",
        workingMemoryDetail: "55 秒轮换冷却，让其他日常动作自然出场",
        workingMemoryTTL: 55
      )
    ),

    // P1 · peek.edge (Floating-Window 3D-Overlap Side Peeking — Bounded 9–11s cycle + 0ms Poke Caught Retract + Hover Caught QBE + PetRub Permit!)
    PetSceneScript(
      intentId: "peek.edge",
      displayName: "窗边偷瞄",
      playbackKind: .sustained(defaultHoldMinSeconds: 9, defaultHoldMaxSeconds: 11, manualHoldSeconds: 10),
      pokePolicy: .transition(SceneTransitionOutcomeSpec(
        targetIntent: "idle.front",
        reason: "窗边偷瞄被当场点破缩回",
        jellyStrength: 0.32,
        moodDelta: 1,
        affectionDelta: 1,
        bubbleTone: .spark,
        entryLine: "！！被当场抓包了，溜了溜了！",
        workingMemoryKind: "recent_peek",
        workingMemoryTitle: "窗边偷瞄刚被抓包",
        workingMemoryDetail: "45 秒冷却，先老实待一会儿",
        workingMemoryTTL: 45
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.20,
        bubbleTone: .speech,
        lines: ["难得允许我靠这么近看…", "哼，摸头算发旁观通行证了哦…"],
        maxResponses: 2,
        capLine: "行吧，那我乖乖在边上多盯一会儿…",
        cooldownMs: 2_200,
        holdExtensionSeconds: 6,
        maxHoldSeconds: 24,
        moodDelta: 5,
        affectionDelta: 3,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: SceneQBEPolicy(
        sceneKey: "peek.edge.caught",
        trigger: .onDirectPoke,
        promptText: "……被你发现我在窗边偷瞄了。",
        defaultTrajectoryHint: "不点将默认装没事慢慢缩回去",
        options: [
          SceneQBEOptionSpec(
            id: "allow_peek",
            label: "继续看吧",
            isPrimary: true,
            outcome: .stayWithReaction(
              jellyStrength: 0.18,
              holdExtensionSeconds: 8,
              maxHoldSeconds: 24,
              moodDelta: 6,
              affectionDelta: 2,
              bubbleTone: .speech,
              line: "那我再正大光明看一会儿。"
            )
          ),
          SceneQBEOptionSpec(
            id: "shoo_away",
            label: "别偷看了",
            isPrimary: false,
            outcome: .transition(SceneTransitionOutcomeSpec(
              targetIntent: "idle.front",
              reason: "QBE被赶回窗后",
              jellyStrength: 0.26,
              moodDelta: 0,
              affectionDelta: 1,
              bubbleTone: .speech,
              entryLine: "行行行，撤了撤了。",
              workingMemoryKind: "recent_peek",
              workingMemoryTitle: "刚被劝退别偷看",
              workingMemoryDetail: "45 秒冷却，暂时不探头打扰",
              workingMemoryTTL: 45
            ))
          ),
        ],
        durationSeconds: 5.0,
        timeoutAuditSummary: "未点击窗边抓包 QBE，按默认走势安静看几秒后自行缩回"
      ),
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_peek",
        workingMemoryTitle: "刚从窗边暗中观察完",
        workingMemoryDetail: "45 秒冷却，保持克制与稀缺感",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: ["嗯，看够了，先不打扰。", "行，风平浪静，先撤为敬。"]
      )
    ),

    // N1a · walk.normal (Full-Screen Angled 3/4 Chill Stroll + Left↔Right Screen Portal Wrap)
    PetSceneScript(
      intentId: "walk.normal",
      displayName: "自然步行",
      playbackKind: .sustained(defaultHoldMinSeconds: 13, defaultHoldMaxSeconds: 18, manualHoldSeconds: 15),
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.30,
        bubbleTone: .speech,
        lines: ["走路呢别戳我肚子呀～", "在巡视桌面领地呢，别捣乱～"],
        maxResponses: nil,
        capLine: nil,
        cooldownMs: 950,
        moodDelta: 1,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .transition(SceneTransitionOutcomeSpec(
        targetIntent: "emotion.happy",
        reason: "溜达中被顺毛开心",
        jellyStrength: 0.26,
        moodDelta: 5,
        affectionDelta: 3,
        bubbleTone: .speech,
        entryLine: "逛着逛着被顺毛，心情真好～",
        armsHeadPetChoreography: true
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_patrol",
        workingMemoryTitle: "刚完成巡逻",
        workingMemoryDetail: "短时冷却，避免连续不停走动",
        workingMemoryTTL: 38,
        bubbleTone: .thought,
        settleLines: ["行吧，就先站这儿了…", "巡视完毕，继续蹲点…", "逛够了，先歇会儿…"]
      )
    ),

    // N1b · walk.strut (60fps Jerry-Swagger Side Strut + Direct Kickoff / Mid-Stride Gear-Shift / Brake)
    PetSceneScript(
      intentId: "walk.strut",
      displayName: "拽步走路",
      playbackKind: .sustained(defaultHoldMinSeconds: 10, defaultHoldMaxSeconds: 16, manualHoldSeconds: 14),
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.30,
        bubbleTone: .speech,
        lines: [
          "别拦路，这片桌面现在归我管…",
          "步伐有点六亲不认，其实灵魂已经躺平…",
          "让一让，正在进行高傲领地巡检…",
        ],
        maxResponses: nil,
        capLine: nil,
        cooldownMs: 950,
        moodDelta: 1,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.22,
        bubbleTone: .speech,
        lines: [
          "走个拽步还有人顺毛，那我腰板再挺直两厘米…",
          "哼，被夸了，今天气场自动续费五秒…",
        ],
        maxResponses: 2,
        capLine: "行了行了，再夸要飘到菜单栏上去了…",
        cooldownMs: 2_000,
        holdExtensionSeconds: 5,
        maxHoldSeconds: 28,
        moodDelta: 5,
        affectionDelta: 3,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_patrol",
        workingMemoryTitle: "刚拽步巡逻完毕",
        workingMemoryDetail: "短时冷却，保持臭屁与淡定反差",
        workingMemoryTTL: 38,
        bubbleTone: .thought,
        settleLines: [
          "巡逻完毕，这片桌面依然归我管。",
          "好，今天的臭屁配额走完了，恢复淡定…",
          "收势站稳，刚才那段不算嚣张，叫松弛感。",
        ]
      )
    ),

    // P4 · dance.hip (60fps Deadpan Hands-Behind-Head Hip-Bump Dance)
    PetSceneScript(
      intentId: "dance.hip",
      displayName: "左右顶胯舞",
      playbackKind: .sustained(defaultHoldMinSeconds: 8, defaultHoldMaxSeconds: 12, manualHoldSeconds: 10),
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.30,
        bubbleTone: .speech,
        lines: [
          "别戳，拍子要乱了…",
          "表面淡人，但胯下自有节拍…",
          "正在认真抽象，请勿打扰…",
        ],
        maxResponses: 3,
        capLine: "行行行，收胯，当我没跳过…",
        cooldownMs: 900,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.24,
        bubbleTone: .speech,
        lines: [
          "居然有人给顶胯伴奏，那再扭两拍♪",
          "得到观众认可，胯部能量 +20%…",
        ],
        maxResponses: 2,
        capLine: "再夸下去真要跳成永动机了…",
        cooldownMs: 1_800,
        holdExtensionSeconds: 5,
        maxHoldSeconds: 22,
        moodDelta: 6,
        affectionDelta: 3,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_dance",
        workingMemoryTitle: "刚跳完招牌顶胯舞",
        workingMemoryDetail: "45 秒冷却，保留安全区发癫稀缺感",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "……刚刚什么都没发生。",
          "短暂发疯完毕，恢复淡人出厂设置。",
          "呼，今日内耗已成功顶飞。",
        ]
      )
    ),

    // T0 · action.rain_walk (Single-Pass Rain Walk Outburst)
    PetSceneScript(
      intentId: "action.rain_walk",
      displayName: "在雨中漫步",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.26,
        bubbleTone: .spark,
        lines: ["踩水花呢别戳我呀♪", "雨中冲刺中，让一让♪"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 950,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.22,
        bubbleTone: .speech,
        lines: ["雨里也要顺毛吗♪"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 1_200,
        moodDelta: 4,
        affectionDelta: 2
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_rain_walk",
        workingMemoryTitle: "刚在雨里放飞跑完",
        workingMemoryDetail: "45 秒冷却，保留稀缺反差感",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "甩甩脚丫上的水珠，凉快多啦～",
          "在雨里疯跑一圈，脑袋一下子清醒了！",
          "呼…雨停了，继续乖乖蹲桌角～",
        ]
      )
    ),

    // N2 / N2b · P0 Physical States & 3-Loop Portal Crash Dizzy Aftermath
    PetSceneScript(
      intentId: "crash.dizzy",
      displayName: "摔晕冒星",
      playbackKind: .sustained(defaultHoldMinSeconds: 8, defaultHoldMaxSeconds: 8, manualHoldSeconds: 8),
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.30,
        bubbleTone: .spark,
        lines: ["别戳啦…我现在看你都有三个重影…", "再晃就要吐出彩虹糖啦…"],
        maxResponses: 2,
        capLine: "彻底晕成一团软泥，先别叫我…",
        cooldownMs: 1_100,
        moodDelta: 0,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .transition(SceneTransitionOutcomeSpec(
        targetIntent: "idle.front",
        reason: "摔晕时被轻抚安抚提前醒神",
        jellyStrength: 0.20,
        moodDelta: 8,
        affectionDelta: 3,
        bubbleTone: .speech,
        entryLine: "呜…世界终于不转了…谢谢你扶我一把！",
        workingMemoryKind: "recent_portal_fall",
        workingMemoryTitle: "刚摔晕被温柔扶醒",
        workingMemoryDetail: "30 秒冷却，心情 +8 / 亲密 +3",
        workingMemoryTTL: 30
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_portal_fall",
        workingMemoryTitle: "刚经历了三次屏幕穿越摔晕",
        workingMemoryDetail: "30 秒冷却，保留虫洞摔晕彩蛋惊喜感",
        workingMemoryTTL: 30,
        bubbleTone: .speech,
        settleLines: ["咳…刚才什么都没发生，地板挺软的…", "晃回神了！刚才绝对是重力出 BUG 了…"]
      )
    ),
    PetSceneScript(
      intentId: "pickup.flail",
      displayName: "被拎起扑腾",
      playbackKind: .physicalMidair,
      pokePolicy: .ignore,
      petRubPolicy: .ignore,
      qbePolicy: nil
    ),
    PetSceneScript(
      intentId: "pickup.fall",
      displayName: "悬空下坠",
      playbackKind: .physicalMidair,
      pokePolicy: .ignore,
      petRubPolicy: .ignore,
      qbePolicy: nil
    ),
    PetSceneScript(
      intentId: "jump.land",
      displayName: "腾跃稳落",
      playbackKind: .oneShot,
      pokePolicy: .ignore,
      petRubPolicy: .ignore,
      qbePolicy: nil
    ),

    // Water Reminder 4-Cup Performance (60fps one-shot; poke/rub give gentle interactive lines)
    PetSceneScript(
      intentId: "action.offer_water",
      displayName: "递水提醒",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.24,
        bubbleTone: .speech,
        lines: ["别光戳我呀，快接过去喝一口！", "水都要晃出来啦，先抿一口嘛…"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 900,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.20,
        bubbleTone: .speech,
        lines: ["摸头收下了，那你也乖乖喝口水哦～"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 3,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil
    ),

    // Bespoke 60fps Feeding Performances (catch -> eat -> emotion -> idle.front)
    PetSceneScript(
      intentId: "eat.chew_sweet",
      displayName: "咔嚓啃零嘴",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.22,
        bubbleTone: .speech,
        lines: ["唔姆唔姆…先让我把这口嚼完嘛～", "腮帮子塞满啦，别戳漏掉饼干渣哦！"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 900,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.18,
        bubbleTone: .speech,
        lines: ["边吃边被摸头，幸福得眼睛都要眯起来了～"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 3,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_eat_performance",
        workingMemoryTitle: "刚美美啃完甜零嘴",
        workingMemoryDetail: "圆肚皮暖烘烘的，余味很香甜",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "唔姆…香脆得刚刚好，圆肚皮超满足～",
          "嘴角还留着一点甜香，谢谢投喂呀…",
        ]
      )
    ),
    PetSceneScript(
      intentId: "eat.drink_sip",
      displayName: "咕嘟吸果汁",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.22,
        bubbleTone: .speech,
        lines: ["咕嘟咕嘟…差一点就呛到啦！", "吸管正吸在兴头上呢，等我咽完这口～"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 900,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.18,
        bubbleTone: .speech,
        lines: ["吨吨吨满血复活，谢谢夸夸！"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 3,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_eat_performance",
        workingMemoryTitle: "刚吨吨喝完饮品",
        workingMemoryDetail: "清爽回甘，精神电量补满",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "哈——清爽满电，叉腰骄傲一下！",
          "咕嘟喝完好舒服，状态瞬间回满啦～",
        ]
      )
    ),
    PetSceneScript(
      intentId: "eat.pop_zing",
      displayName: "噼啪跳跳糖",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.26,
        bubbleTone: .speech,
        lines: ["噼里啪啦！！舌头在放烟花别戳我呀！", "哇啊——又弹起来一颗！！"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 850,
        moodDelta: 3,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.20,
        bubbleTone: .speech,
        lines: ["哈哈好痒！嘴里噼啪响着还在原地起跳♪"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_300,
        moodDelta: 3,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_eat_performance",
        workingMemoryTitle: "刚吃完噼啪跳跳糖",
        workingMemoryDetail: "酸甜气泡后劲十足，脚底发痒想跳舞",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "酸酸甜甜噼里啪啦，感觉脚底装了弹簧♪",
          "这跳跳糖后劲太上头啦，还想再蹦两下～",
        ]
      )
    ),
    PetSceneScript(
      intentId: "eat.spicy_burst",
      displayName: "嘶哈喷火辣",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.26,
        bubbleTone: .speech,
        lines: ["嘶哈——别戳了别戳了嘴要冒烟啦！", "呼呼呼…辣到眼眶发红了，快给我扇风！"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 850,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.20,
        bubbleTone: .speech,
        lines: ["呜呜被顺毛好像稍微降了 0.5 度…还是好辣！"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_300,
        moodDelta: 3,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_eat_performance",
        workingMemoryTitle: "刚被神秘辣椒辣冒烟",
        workingMemoryDetail: "脸蛋红扑扑的，刚偷偷把辣椒藏起来",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "嘶哈…偷偷把辣椒藏背后了，下次先备杯冰果汁…",
          "呼——脸终于降回常温了，居然有点上头…",
        ]
      )
    ),

    // Phase 2 Original-Meme-Accurate 60fps Living Expansion Poses (all strictly `.oneShot`: idle -> pose -> idle)
    PetSceneScript(
      intentId: "pose.chin_rest_stand",
      displayName: "单手托腮",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.24,
        bubbleTone: .speech,
        lines: ["嘘…别打断，我正想到宇宙第 42 号问题…", "托着腮呢，别戳歪我的哲学重心…"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 900,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.18,
        bubbleTone: .speech,
        lines: ["边深思边被顺毛，大脑彻底进入低功耗舒适区…"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 4,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_expansion_pose",
        workingMemoryTitle: "刚单手托腮深度思考",
        workingMemoryDetail: "表面平静，内心戏已经演完三季",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "……好了，刚刚那段放空含金量极高。",
          "把手放下来了，结论是：今天先不内耗。",
        ]
      )
    ),
    PetSceneScript(
      intentId: "pose.chin_rest_squat",
      displayName: "蹲姿托腮",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.24,
        bubbleTone: .speech,
        lines: ["乖乖蹲成一颗圆球呢，轻点戳呀～", "在认真听你敲键盘呢，别戳歪我的小下巴…"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 900,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.18,
        bubbleTone: .speech,
        lines: ["蹲着被顺毛好安心呀，感觉像揣进暖暖的口袋里…"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 4,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_expansion_pose",
        workingMemoryTitle: "刚乖乖蹲地双手托腮",
        workingMemoryDetail: "治愈值补满，轻盈站回桌角",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "嘿嘿，蹲了一小会儿腿有点软，站起来活动下～",
          "刚刚是在认真仰望你哦。",
        ]
      )
    ),
    PetSceneScript(
      intentId: "pose.chin_rest_prone",
      displayName: "趴地托腮",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.26,
        bubbleTone: .speech,
        lines: ["别戳我翘起来的小脚丫啦好痒！", "刚找到最舒服的趴地角度呢，别打扰我晃脚～"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 900,
        moodDelta: 3,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.18,
        bubbleTone: .speech,
        lines: ["趴着晃脚还有人顺背，这日子太松弛啦～"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 5,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_expansion_pose",
        workingMemoryTitle: "刚趴地跷脚放空",
        workingMemoryDetail: "脚丫晃够了，拍拍圆肚皮站起",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "唔…趴地板挺凉快的，拍拍肚皮起来继续陪你～",
          "脚丫晃够了，松弛感满格！",
        ]
      )
    ),
    PetSceneScript(
      intentId: "pose.cheek_rest",
      displayName: "歪头托腮",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.24,
        bubbleTone: .speech,
        lines: ["嗯？我正温柔歪头营业呢，被你戳破功啦～", "贴着腮帮呢，软不软呀？"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 900,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.18,
        bubbleTone: .speech,
        lines: ["嘿嘿，歪头贴贴加顺毛，今天心情直线上升～"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 4,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_expansion_pose",
        workingMemoryTitle: "刚歪头单手托腮微笑",
        workingMemoryDetail: "乖巧营业完毕，恢复淡定站姿",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "好啦，今日份乖巧微笑额度用完～",
          "把手放下来，继续淡定陪工。",
        ]
      )
    ),
    PetSceneScript(
      intentId: "pose.kungfu",
      displayName: "功夫马步",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.28,
        bubbleTone: .spark,
        lines: ["扎马步最忌分心！别戳我圆肚皮呀！", "哈！上掌下拳正运气呢——轻点戳！"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 850,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.20,
        bubbleTone: .speech,
        lines: ["承让承让，摸头就算拜入本蛙门下啦～"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 4,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_expansion_pose",
        workingMemoryTitle: "刚扎完一套经典功夫马步",
        workingMemoryDetail: "跳步稳稳落地，内力满满",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "收势吐纳完毕，这套马步够镇住整个桌面了。",
          "嘿嘿，落地稳得纹丝不动，本蛙底盘很扎实的！",
        ]
      )
    ),
    PetSceneScript(
      intentId: "pose.battle_stance",
      displayName: "战斗双拳",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.30,
        bubbleTone: .spark,
        lines: ["哈！正双拳护胸呢别偷袭我圆肚皮！", "喂喂喂，重心差点被你戳歪了！"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 850,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.20,
        bubbleTone: .speech,
        lines: ["咳…别在决斗中途摸头，气势都软掉了…"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 4,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_expansion_pose",
        workingMemoryTitle: "刚摆过硬气战斗双拳",
        workingMemoryDetail: "威风两秒半，收拳恢复淡定",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "呼…刚刚那个怒视够凶吧？其实手心有点出汗。",
          "收拳！本蛙可是练过的，只是平时低调…",
        ]
      )
    ),
    PetSceneScript(
      intentId: "pose.high_kick",
      displayName: "功夫飞踢",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.32,
        bubbleTone: .spark,
        lines: ["哈呀——！腿正抬在半空呢别戳支撑脚！", "哇啊别捣乱，差点表演平地摔！"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 850,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.20,
        bubbleTone: .speech,
        lines: ["这记飞踢帅吧？摸头算全场最佳颁奖啦～"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 4,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_expansion_pose",
        workingMemoryTitle: "刚踢出一记高抬腿飞踢",
        workingMemoryDetail: "腿长虽然有限，但气势拉满两米八",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "呼——这记飞踢把今日份烦恼全踢出屏幕外了！",
          "落地稳稳的，筋拉得有点酸但很值得。",
        ]
      )
    ),
    PetSceneScript(
      intentId: "pose.shadow_box",
      displayName: "打空气拳",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.30,
        bubbleTone: .spark,
        lines: ["别拦着！我正跟空气里的 BUG 决战呢！", "左直拳右勾拳——哎别戳我肚子！"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 850,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.20,
        bubbleTone: .speech,
        lines: ["嘿嘿，想象中的反派已经被我一套连招 KO 了！"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 4,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_expansion_pose",
        workingMemoryTitle: "刚与想象中的敌人过完招",
        workingMemoryDetail: "空气连招全胜收手，淡定归位",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "空气里的隐形怪兽已被全数击退，桌面安全了。",
          "呼…刚刚那套直拳勾拳自己都觉得有点帅。",
        ]
      )
    ),
    PetSceneScript(
      intentId: "pose.green_gloves",
      displayName: "绿手套拳",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.30,
        bubbleTone: .spark,
        lines: ["砰砰！我都戴上亮绿拳击手套了你还敢戳！", "这副手套只用来替你锤爆烦恼，别乱碰！"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 850,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.20,
        bubbleTone: .speech,
        lines: ["行吧看在顺毛的份上，我把绿手套偷偷藏回身后～"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 4,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_expansion_pose",
        workingMemoryTitle: "刚亮出亮绿拳击手套碰拳",
        workingMemoryDetail: "拳套已麻利背手藏好，深藏功与名",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "拳套背手收好了，记住本蛙是有装备的。",
          "砰砰碰拳手感真不错，下次有难搞的事叫我上！",
        ]
      )
    ),
    PetSceneScript(
      intentId: "pose.defiance",
      displayName: "以下犯上",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.30,
        bubbleTone: .spark,
        lines: ["以下犯上中！……好吧你轻点戳…", "还敢反戳回来？！我、我这就把手收回去还不行吗！"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 850,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.20,
        bubbleTone: .speech,
        lines: ["唔…突然顺毛干嘛，我刚才的冷漠全作废好了…"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 4,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_expansion_pose",
        workingMemoryTitle: "刚壮着胆子以下犯上了一回",
        workingMemoryDetail: "冷漠嚣张两秒，光速恢复乖巧",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "咳咳…刚才那段以下犯上纯属节目效果，别扣我零食…",
          "瞬间乖巧，今天桌面还是听你的好了…",
        ]
      )
    ),
    PetSceneScript(
      intentId: "pose.finger_wag",
      displayName: "单指挑衅",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.28,
        bubbleTone: .spark,
        lines: ["摇手指呢——你没资格管！……哎轻点戳啦！", "不行就是不行，再戳我也只多摇一下！"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 850,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.20,
        bubbleTone: .speech,
        lines: ["哼…摸头就想收买我？好吧，勉强准你管一点点…"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 4,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_expansion_pose",
        workingMemoryTitle: "刚傲娇竖起单指说你没资格管",
        workingMemoryDetail: "嘴硬完毕，乖乖放下小手指",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "哼，原则守住了，本蛙很有主见的。",
          "手指放下来了，其实你管一管我也不是不行…",
        ]
      )
    ),
    PetSceneScript(
      intentId: "pose.arms_crossed",
      displayName: "抱臂不爽",
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.28,
        bubbleTone: .spark,
        lines: ["哼！正抱臂生闷气呢，别以为戳一下就能糊弄过去！", "皱着眉呢看不见吗？至少要半块饼干才肯松手！"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 850,
        moodDelta: 1,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.20,
        bubbleTone: .speech,
        lines: ["唔…被顺毛顺得眉头都展平了，算了不跟你计较了…"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 1_400,
        moodDelta: 5,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_expansion_pose",
        workingMemoryTitle: "刚抱臂皱眉生了一会儿闷气",
        workingMemoryDetail: "深叹一口气自己消气，恢复淡定",
        workingMemoryTTL: 45,
        bubbleTone: .thought,
        settleLines: [
          "呼——叹完这口气就算翻篇了，淡人不记隔夜仇。",
          "眉头松开了，下次记得先夸我两句。",
        ]
      )
    ),
  ] + [
    ("dance.world_abandons_me", "世界抛弃我"),
    ("dance.synchronized_crew", "齐舞"),
    ("dance.social_shuffle", "社会摇"),
    ("dance.kpop_sync", "K-pop 齐舞"),
    ("dance.shadow_flow", "影流之舞"),
    ("dance.mvp", "MVP 舞"),
    ("dance.victory", "胜利之舞"),
  ].map { id, title in
    PetSceneScript(
      intentId: id,
      displayName: title,
      playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.28,
        bubbleTone: .speech,
        lines: ["正跳《\(title)》到副歌呢！再戳一下我就先收势～"],
        maxResponses: 1,
        capLine: nil,
        cooldownMs: 500,
        moodDelta: 2,
        affectionDelta: 1,
        allowsAgitationOverflowToGrievance: false
      )),
      petRubPolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.22,
        bubbleTone: .speech,
        lines: ["被你夸得跳得更起劲了♪", "谢谢捧场！这支舞专门献给你♪"],
        maxResponses: 2,
        capLine: nil,
        cooldownMs: 1_800,
        moodDelta: 4,
        affectionDelta: 2,
        allowsAgitationOverflowToGrievance: false
      )),
      qbePolicy: nil,
      naturalExitPolicy: SceneNaturalExitPolicy(
        workingMemoryKind: "recent_music_dance",
        workingMemoryTitle: "刚演完「\(title)」",
        workingMemoryDetail: "30 分钟自主大舞冷却，保持稀缺高光感",
        workingMemoryTTL: 1_800,
        bubbleTone: .thought,
        settleLines: [
          "呼…刚才那段《\(title)》还不错吧？",
          "收势！本蛙的隐藏舞魂暂时封印…",
          "跳完浑身舒坦，今天份运动达标啦♪",
          "谢幕鞠躬～需要返场随时再叫我！",
        ]
      )
    )
  })
}
