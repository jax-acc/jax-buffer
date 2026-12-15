import Foundation

// MARK: - Slice 2: Pluggable Feeding, Taste Memory & 5-Drive Metabolism

public enum HungerPace: String, CaseIterable, Sendable, Codable, Equatable {
  case gentle
  case balanced
  case lively

  public var label: String {
    switch self {
    case .gentle: return "舒缓"
    case .balanced: return "适中"
    case .lively: return "活跃"
    }
  }

  /// Base idle satiety drain per second (zero-punishment, never starves).
  /// - gentle: ~1.8h from 80 -> 30
  /// - balanced: ~35min from 80 -> 30
  /// - lively: ~10min from 80 -> 30 (ideal for fast interactive testing)
  public var baseIdleDrainPerSecond: Double {
    switch self {
    case .gentle: return 0.008
    case .balanced: return 0.024
    case .lively: return 0.085
    }
  }
}

public enum SnackKind: String, CaseIterable, Identifiable, Sendable, Codable, Equatable {
  case oatBiscuit
  case vitalJuice
  case creamCandy
  case mysteryChili
  case warmMilk
  case poppingCandy

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .oatBiscuit: return "燕麦脆饼"
    case .vitalJuice: return "元气果汁"
    case .creamCandy: return "奶油糖球"
    case .mysteryChili: return "神秘辣椒"
    case .warmMilk: return "暖白热奶"
    case .poppingCandy: return "酸甜跳跳糖"
    }
  }

  public var shortLabel: String {
    switch self {
    case .oatBiscuit: return "燕麦饼"
    case .vitalJuice: return "元气汁"
    case .creamCandy: return "奶油糖"
    case .mysteryChili: return "神秘辣"
    case .warmMilk: return "热牛奶"
    case .poppingCandy: return "跳跳糖"
    }
  }

  /// Relative path inside the active pack's `images/` directory for the bespoke 3D matte-clay prop art.
  public var propAssetRelativePath: String {
    switch self {
    case .oatBiscuit: return "props/snack_oat_biscuit.png"
    case .vitalJuice: return "props/snack_vital_juice.png"
    case .creamCandy: return "props/snack_cream_candy.png"
    case .mysteryChili: return "props/snack_mystery_chili.png"
    case .warmMilk: return "props/snack_warm_milk.png"
    case .poppingCandy: return "props/snack_popping_candy.png"
    }
  }

  /// Optional future 60fps bespoke eating animation intent slot (gracefully falls back when absent).
  public var preferredEatClipIntent: String {
    switch self {
    case .oatBiscuit, .creamCandy: return "eat.chew_sweet"
    case .vitalJuice, .warmMilk: return "eat.drink_sip"
    case .mysteryChili: return "eat.spicy_burst"
    case .poppingCandy: return "eat.pop_zing"
    }
  }

  public var tagline: String {
    switch self {
    case .oatBiscuit: return "饱食 +26 · 吃饱巡街，连吃两块会口干"
    case .vitalJuice: return "精力 +24 · 提神顶胯，满电硬灌嗨舞"
    case .creamCandy: return "心情 +18 · 哄娃甜点，高心情逗大笑"
    case .mysteryChili: return "失控彩蛋 · 单颗雨跑，连吃两颗社会摇"
    case .warmMilk: return "安神助眠 · 暖洋洋哄去坐地打盹"
    case .poppingCandy: return "整活盲盒 · 随机解锁一支 60fps 音乐大舞"
    }
  }

  public var satietyDelta: Double {
    switch self {
    case .oatBiscuit: return 26
    case .vitalJuice: return 12
    case .creamCandy: return 8
    case .mysteryChili: return 6
    case .warmMilk: return 10
    case .poppingCandy: return 4
    }
  }

  public var energyDelta: Double {
    switch self {
    case .oatBiscuit: return 4
    case .vitalJuice: return 24
    case .creamCandy: return 2
    case .mysteryChili: return -6
    case .warmMilk: return 16
    case .poppingCandy: return -4
    }
  }

  public var moodDelta: Double {
    switch self {
    case .oatBiscuit: return 5
    case .vitalJuice: return 8
    case .creamCandy: return 18
    case .mysteryChili: return 14
    case .warmMilk: return 12
    case .poppingCandy: return 16
    }
  }

  public var affectionDelta: Double {
    switch self {
    case .oatBiscuit: return 1.5
    case .vitalJuice: return 2.5
    case .creamCandy: return 6.0
    case .mysteryChili: return 4.0
    case .warmMilk: return 5.0
    case .poppingCandy: return 4.5
    }
  }

  /// Ritual/stunt treats (`mysteryChili`, `warmMilk`, `poppingCandy`) bypass the strict overfull block
  /// so users can always coax a nap or spark a performance without hitting a dead end.
  public var bypassesOverfullGuard: Bool {
    switch self {
    case .mysteryChili, .warmMilk, .poppingCandy: return true
    case .oatBiscuit, .vitalJuice, .creamCandy: return false
    }
  }
}

/// Expressive reaction archetype resolved by the Feeding & Flavor Chemistry Engine.
public enum FeedingReactionKind: String, Sendable, Codable, Equatable {
  case warmSmile
  case bellyLaugh
  case strutDigest
  case dryBiscuitWater
  case hipDanceBoost
  case energyOverloadDance
  case spicyRainWalk
  case spicyDoubleDance
  case iceFireComboLaugh
  case cozyMilkNap
  case poppingDanceBox
  case cravingFulfilled
  case overfullDigest
  case pickyComplain
}

public struct FeedingOutcome: Sendable, Equatable {
  public let snack: SnackKind
  public let accepted: Bool
  public let isTooFull: Bool
  public let isPickyRepeat: Bool
  public let triggersSpicyDance: Bool
  public let fulfilledCraving: Bool
  public let reactionKind: FeedingReactionKind
  public let consecutiveSameCount: Int
  public let satietyDelta: Double
  public let energyDelta: Double
  public let moodDelta: Double
  public let affectionDelta: Double
  public let reactionBubble: String
  public let summary: String

  public init(
    snack: SnackKind,
    accepted: Bool,
    isTooFull: Bool,
    isPickyRepeat: Bool,
    triggersSpicyDance: Bool,
    fulfilledCraving: Bool = false,
    reactionKind: FeedingReactionKind = .warmSmile,
    consecutiveSameCount: Int,
    satietyDelta: Double,
    energyDelta: Double,
    moodDelta: Double,
    affectionDelta: Double,
    reactionBubble: String,
    summary: String
  ) {
    self.snack = snack
    self.accepted = accepted
    self.isTooFull = isTooFull
    self.isPickyRepeat = isPickyRepeat
    self.triggersSpicyDance = triggersSpicyDance
    self.fulfilledCraving = fulfilledCraving
    self.reactionKind = reactionKind
    self.consecutiveSameCount = consecutiveSameCount
    self.satietyDelta = satietyDelta
    self.energyDelta = energyDelta
    self.moodDelta = moodDelta
    self.affectionDelta = affectionDelta
    self.reactionBubble = reactionBubble
    self.summary = summary
  }
}

@MainActor
public protocol FeedingEngineAdapter: ObservableAdapter {
  var isEnabled: Bool { get }
  var hungerPace: HungerPace { get }
  var lastSnack: SnackKind? { get }
  var consecutiveSameCount: Int { get }
  var totalFedCount: Int { get }
  var favoriteSnack: SnackKind? { get }
  var activeCraving: SnackKind? { get }
  var activeCravingLine: String? { get }

  func setEnabled(_ enabled: Bool)
  func setHungerPace(_ pace: HungerPace)
  func satietyDrainPerSecond(currentIntent: String, focusProtected: Bool) -> Double
  func refreshCravingIfNeeded(currentAffect: AffectState, dayPhase: DayPhase, force: Bool, nowMs: Int64) -> SnackKind?
  func activeCravingSnapshot(nowMs: Int64) -> (snack: SnackKind, line: String)?
  func feed(_ snack: SnackKind, currentAffect: AffectState, nowMs: Int64) -> FeedingOutcome
}

public extension FeedingEngineAdapter {
  var plane: DigitalHumanPlane { .capability }
}

/// Default pluggable Feeding, Flavor Chemistry & Craving Engine.
/// - Distinct snack personalities & contextual combos (dry biscuit ×2 -> water, chili + juice -> ice-fire laugh,
///   chili ×2 -> social shuffle / shadow flow, full-energy juice -> kpop/crew dance, warm milk -> nap, popping candy -> dance box)
/// - Specific snack cravings (`beg.food`) that reward fulfilling Naiwa's unspoken wish
/// - Tracks consecutive repeat snacks (`>= 3` triggers cute picky-eater complaint instead of blind +mood)
/// - Protects against overfeeding on staples (`satiety >= 92`) with cozy digestion instead of sulking
/// - Zero punishment: never starves or penalizes offline users.
@MainActor
public final class TasteMemoryFeedingAdapter: FeedingEngineAdapter {
  public let adapterId = "capability.feeding.taste_memory.v1"
  public let displayName = "喂食与风味化学引擎"
  public private(set) var isEnabled: Bool = true
  public private(set) var hungerPace: HungerPace = .gentle
  public private(set) var lastSnack: SnackKind? = nil
  public private(set) var consecutiveSameCount: Int = 0
  public private(set) var totalFedCount: Int = 0
  public private(set) var activeCraving: SnackKind? = nil
  public private(set) var activeCravingLine: String? = nil

  private var feedCounts: [SnackKind: Int] = [:]
  private var lastChiliAtMs: Int64 = 0
  private var cravingExpiresAtMs: Int64 = 0
  private var lastSummary: String = "就绪 · 6款风味化学反应待命"

  public var health: AdapterHealth { isEnabled ? .active : .disabled }

  public var favoriteSnack: SnackKind? {
    feedCounts.max(by: { $0.value < $1.value })?.key
  }

  public init(enabled: Bool = true, pace: HungerPace = .gentle) {
    self.isEnabled = enabled
    self.hungerPace = pace
  }

  public func setEnabled(_ enabled: Bool) {
    isEnabled = enabled
    if !enabled {
      activeCraving = nil
      activeCravingLine = nil
      cravingExpiresAtMs = 0
      lastSummary = "已停用（饱食不再消耗，关闭讨食行为）"
    } else {
      lastSummary = "运行中 · 饥饿节奏：\(hungerPace.label)"
    }
  }

  public func setHungerPace(_ pace: HungerPace) {
    hungerPace = pace
    if isEnabled {
      lastSummary = "运行中 · 饥饿节奏：\(pace.label)"
    }
  }

  public func satietyDrainPerSecond(currentIntent: String, focusProtected: Bool) -> Double {
    guard isEnabled else { return 0.0 }
    let base = hungerPace.baseIdleDrainPerSecond
    let multiplier: Double
    switch currentIntent {
    case "dance.hip", "dance.world_abandons_me", "dance.synchronized_crew", "dance.social_shuffle",
         "dance.kpop_sync", "dance.shadow_flow", "dance.mvp", "dance.victory":
      multiplier = 3.2
    case "walk.strut", "action.rain_walk":
      multiplier = 2.4
    case "walk.normal":
      multiplier = 1.6
    default:
      multiplier = focusProtected ? 0.5 : 1.0
    }
    return base * multiplier
  }

  public func activeCravingSnapshot(nowMs: Int64) -> (snack: SnackKind, line: String)? {
    guard isEnabled, let snack = activeCraving, let line = activeCravingLine else { return nil }
    if cravingExpiresAtMs > 0 && nowMs > cravingExpiresAtMs {
      activeCraving = nil
      activeCravingLine = nil
      cravingExpiresAtMs = 0
      return nil
    }
    return (snack, line)
  }

  @discardableResult
  public func refreshCravingIfNeeded(
    currentAffect: AffectState,
    dayPhase: DayPhase,
    force: Bool = false,
    nowMs: Int64
  ) -> SnackKind? {
    guard isEnabled else { return nil }
    if !force, let existing = activeCravingSnapshot(nowMs: nowMs) {
      return existing.snack
    }
    let chosen: SnackKind
    let line: String
    if currentAffect.satiety < 35 {
      chosen = .oatBiscuit
      line = "肚子咕噜噜了，好想啃块香脆燕麦饼…"
    } else if dayPhase == .lateNight || currentAffect.energy < 38 {
      chosen = .warmMilk
      line = "有点犯困，想喝一口暖暖的热牛奶…"
    } else if currentAffect.energy < 58 {
      chosen = .vitalJuice
      line = "电量掉格了，好想吸一口冰爽元气汁…"
    } else if currentAffect.mood < 58 {
      chosen = .creamCandy
      line = "心里有点闷，想悄悄含一颗奶油糖…"
    } else if currentAffect.boredom >= 62 {
      let playful: [(SnackKind, String)] = [
        (.poppingCandy, "嘴淡得慌，想来颗噼里啪啦的跳跳糖整段活…"),
        (.mysteryChili, "突然有点想作死啃一口神秘辣椒…"),
      ]
      let pick = playful[Int((nowMs / 1000) % Int64(playful.count))]
      chosen = pick.0
      line = pick.1
    } else {
      let pool: [(SnackKind, String)] = [
        (.creamCandy, "突然有点嘴馋，想吃一颗奶油糖球…"),
        (.vitalJuice, "想喝口元气果汁提提神…"),
        (.poppingCandy, "好想含颗跳跳糖，给你整一段厉害的…"),
        (.oatBiscuit, "嘴里空空的，想嚼块燕麦脆饼…"),
      ]
      let pick = pool[Int((nowMs / 1000) % Int64(pool.count))]
      chosen = pick.0
      line = pick.1
    }
    activeCraving = chosen
    activeCravingLine = line
    cravingExpiresAtMs = nowMs + 180_000 // 3 minutes gentle wish window
    return chosen
  }

  private func pickLine(_ lines: [String]) -> String {
    guard !lines.isEmpty else { return "" }
    return lines[(totalFedCount + consecutiveSameCount) % lines.count]
  }

  public func feed(_ snack: SnackKind, currentAffect: AffectState, nowMs: Int64) -> FeedingOutcome {
    guard isEnabled else {
      return FeedingOutcome(
        snack: snack,
        accepted: false,
        isTooFull: false,
        isPickyRepeat: false,
        triggersSpicyDance: false,
        fulfilledCraving: false,
        reactionKind: .warmSmile,
        consecutiveSameCount: consecutiveSameCount,
        satietyDelta: 0,
        energyDelta: 0,
        moodDelta: 0,
        affectionDelta: 0,
        reactionBubble: "喂食模块已关闭哦",
        summary: "喂食模块处于停用态，未执行投喂"
      )
    }

    // Overfull protection (satiety >= 92) on staples/regular snacks; ritual/stunt treats bypass cleanly.
    if currentAffect.satiety >= 92 && !snack.bypassesOverfullGuard {
      let bubble = pickLine([
        "嗝——圆肚皮已经鼓鼓的啦，先坐着消会儿食…",
        "撑住啦…再吃一口就要滚成圆球了，歇会儿嘛…",
        "饱到发光了！先让小肚皮喘口气吧…",
      ])
      lastSummary = "吃撑消食（饱食 \(Int(round(currentAffect.satiety)))）"
      return FeedingOutcome(
        snack: snack,
        accepted: false,
        isTooFull: true,
        isPickyRepeat: false,
        triggersSpicyDance: false,
        fulfilledCraving: false,
        reactionKind: .overfullDigest,
        consecutiveSameCount: consecutiveSameCount,
        satietyDelta: 0,
        energyDelta: 0,
        moodDelta: 0,
        affectionDelta: 0,
        reactionBubble: bubble,
        summary: "饱食已达 \(Int(round(currentAffect.satiety)))，触发吃撑消食保护"
      )
    }

    let previousSnack = lastSnack
    if lastSnack == snack {
      consecutiveSameCount += 1
    } else {
      lastSnack = snack
      consecutiveSameCount = 1
    }
    totalFedCount += 1
    feedCounts[snack, default: 0] += 1

    let matchedCraving = (activeCravingSnapshot(nowMs: nowMs)?.snack == snack)
    if matchedCraving {
      activeCraving = nil
      activeCravingLine = nil
      cravingExpiresAtMs = 0
    }

    // Picky repeat applies to normal snacks on 3+ consecutive bites (popping candy & warm milk stay playful/gentle).
    let isPicky = consecutiveSameCount >= 3 && snack != .poppingCandy && snack != .warmMilk
    let isSpicy = (snack == .mysteryChili)
    let isIceFireCombo = (snack == .vitalJuice && previousSnack == .mysteryChili && (nowMs - lastChiliAtMs) <= 45_000)

    if isSpicy {
      lastChiliAtMs = nowMs
    }

    let satDelta = isPicky ? round(snack.satietyDelta * 0.75) : snack.satietyDelta
    let engDelta = snack.energyDelta
    let baseMoodDelta = isPicky ? -4.0 : snack.moodDelta
    let baseAffDelta = isPicky ? 0.0 : snack.affectionDelta
    let moodDelta = matchedCraving ? min(26.0, baseMoodDelta + 8.0) : baseMoodDelta
    let affDelta = matchedCraving ? (baseAffDelta * 2.0) : baseAffDelta

    let reactionKind: FeedingReactionKind
    let bubble: String

    if isSpicy {
      if consecutiveSameCount >= 2 {
        reactionKind = .spicyDoubleDance
        bubble = isPicky
          ? pickLine([
            "还喂辣椒？！本蛙彻底失控要开跳散热啦！！",
            "嘴唇要喷火啦！！不管了先跳一段降降温！！",
          ])
          : pickLine([
            "双倍辣上头啦！！脚已经自己开始摇了！",
            "辣出电音节奏了！！快看本蛙原地起飞！",
            "嘶哈嘶哈——这辣度直接激活隐藏舞魂！！",
          ])
      } else {
        reactionKind = .spicyRainWalk
        bubble = pickLine([
          "好辣好辣！！快跑进雨里冲冲凉散热！！",
          "嘶——头顶要冒烟啦！冲进雨里撒欢降温去！！",
          "救命怎么这么辣！！急需一场大雨浇浇头！！",
        ])
      }
    } else if isIceFireCombo {
      reactionKind = .iceFireComboLaugh
      bubble = pickLine([
        "冰火两重天！！咕嘟一口彻底活过来啦哈哈哈！",
        "辣完猛吸冰果汁——爽到原地打滚哈哈哈！",
      ])
    } else if matchedCraving && !isPicky {
      reactionKind = .cravingFulfilled
      bubble = pickLine([
        "诶…你怎么知道我正好想吃\(snack.displayName)！专门给你演一段！",
        "正馋\(snack.displayName)呢就被你读心了！接好本蛙的谢礼舞台！",
        "哇！刚好就是最想吃的\(snack.displayName)！今天必须认真营业一段！",
      ])
    } else if isPicky {
      reactionKind = .pickyComplain
      bubble = pickLine([
        "连吃 \(consecutiveSameCount) 次\(snack.displayName)啦，换个风味嘛！",
        "嘴里全是\(snack.displayName)味儿啦，下次投喂点别的行不行…",
        "虽然也挺好吃，但连续 \(consecutiveSameCount) 次真的会腻哦…",
      ])
    } else {
      switch snack {
      case .oatBiscuit:
        if consecutiveSameCount == 2 {
          reactionKind = .dryBiscuitWater
          bubble = pickLine([
            "咔嚓…连啃两块有点干，顺便端杯水咱俩一起喝！",
            "嚼嚼嚼…饼干太香但有点噎，我抱杯水来咱俩一起润润喉！",
          ])
        } else if currentAffect.satiety < 35 {
          reactionKind = .warmSmile
          bubble = pickLine([
            "呜…终于有燕麦干粮垫肚子了，真香…",
            "咔嚓咔嚓！饿得前胸贴后背，这块脆饼救大命了…",
          ])
        } else {
          reactionKind = .strutDigest
          bubble = pickLine([
            "吃饱喝足！迈着圆肚出去巡两圈街消食～",
            "咔嚓真脆！电量饱满，出去大摇大摆遛一圈～",
            "香香的麦香味～走，巡视一下今天的桌面领地！",
          ])
        }
      case .vitalJuice:
        if currentAffect.energy >= 75 {
          reactionKind = .energyOverloadDance
          bubble = pickLine([
            "满电再灌元气汁——能量溢出，根本停不下来！",
            "电量飙到 200% 了！快让开，本蛙要释放大招啦！",
          ])
        } else {
          reactionKind = .hipDanceBoost
          bubble = pickLine([
            "咕嘟咕嘟，电量回满！先淡定顶两拍热个身♪",
            "冰冰凉凉好提神！趁劲头上来了晃两拍♪",
            "吸溜一口元气满格！情绪稳定但胯先动起来了♪",
          ])
        }
      case .creamCandy:
        if currentAffect.mood < 52 {
          reactionKind = .warmSmile
          bubble = pickLine([
            "甜甜的奶油糖…哼，那勉强原谅一半吧。",
            "嘴里化开奶香味了…行吧，今天就不内耗了。",
          ])
        } else if currentAffect.mood >= 82 {
          reactionKind = .bellyLaugh
          bubble = pickLine([
            "甜到彻底破防哈哈哈！圆肚皮乐开花啦！",
            "奶油糖加满格好心情，直接笑到满地打滚哈哈哈！",
          ])
        } else {
          reactionKind = .warmSmile
          bubble = pickLine([
            "唔～奶油糖球甜到心里去了…",
            "含着奶糖腮帮子鼓鼓的，今天也被好好投喂了呢…",
            "软绵绵的甜味…偷偷开心三秒钟～",
          ])
        }
      case .warmMilk:
        reactionKind = .cozyMilkNap
        bubble = pickLine([
          "暖洋洋的热牛奶…眼皮一下子就软下来了，先打个盹…",
          "呼——捧着热奶喝完好舒服，脑袋开始一点一点的了…",
          "肚皮暖烘烘的，世界静音了…我先眯一小会儿哦…",
        ])
      case .poppingCandy:
        reactionKind = .poppingDanceBox
        bubble = pickLine([
          "噼里啪啦！嘴里在放烟花，接好本蛙的即兴大秀！",
          "滋啦滋啦——跳跳糖踩到节拍器了，灯光准备！",
          "哇塞在舌尖炸开啦！随机盲盒舞台现在开演！",
        ])
      case .mysteryChili:
        reactionKind = .spicyRainWalk
        bubble = pickLine([
          "好辣好辣！！快跑进雨里冲冲凉散热！！",
          "嘶——头顶要冒烟啦！冲进雨里撒欢降温去！！",
        ])
      }
    }

    let summary: String
    if matchedCraving {
      summary = "命中嘴馋心愿「\(snack.displayName)」触发高光演出（亲密翻倍 +\(Int(round(affDelta)))）"
    } else if isIceFireCombo {
      summary = "触发隐藏组合「辣+冰果汁」冰火爽翻大笑！"
    } else if isSpicy {
      summary = consecutiveSameCount >= 2
        ? "连喂 \(consecutiveSameCount) 颗「\(snack.displayName)」触发双倍辣大舞彩蛋"
        : "喂食「\(snack.displayName)」触发雨中散热撒欢（饱食+\(Int(satDelta)) 心情+\(Int(moodDelta))）"
    } else if isPicky {
      summary = "连喂 \(consecutiveSameCount) 次「\(snack.displayName)」触发挑食吐槽（心情 \(Int(moodDelta))）"
    } else {
      summary = "喂食「\(snack.displayName)」→ \(reactionKind.rawValue)（饱食+\(Int(satDelta)) 精力\(engDelta >= 0 ? "+\(Int(engDelta))" : "\(Int(engDelta))") 心情+\(Int(moodDelta))）"
    }
    lastSummary = summary

    return FeedingOutcome(
      snack: snack,
      accepted: true,
      isTooFull: false,
      isPickyRepeat: isPicky,
      triggersSpicyDance: isSpicy,
      fulfilledCraving: matchedCraving,
      reactionKind: reactionKind,
      consecutiveSameCount: consecutiveSameCount,
      satietyDelta: satDelta,
      energyDelta: engDelta,
      moodDelta: moodDelta,
      affectionDelta: affDelta,
      reactionBubble: bubble,
      summary: summary
    )
  }

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    var metrics: [String: String] = [
      "节奏": hungerPace.label,
      "累计投喂": "\(totalFedCount) 次",
    ]
    if let fav = favoriteSnack {
      metrics["常吃偏好"] = fav.displayName
    }
    if let craving = activeCravingSnapshot(nowMs: nowMs)?.snack {
      metrics["此刻嘴馋"] = craving.displayName
    }
    if let last = lastSnack {
      metrics["最近零食"] = "\(last.displayName) ×\(consecutiveSameCount)"
    }
    return AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .capability,
      health: health,
      summary: lastSummary,
      metrics: metrics,
      updatedAtMs: nowMs
    )
  }
}
