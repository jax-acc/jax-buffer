import Foundation

// MARK: - System 1 Default Fast Brain: Transparent Utility AI Cognition Adapter

/// Deterministic, <1ms, zero-token System 1 fast brain using explicit Utility AI scoring.
/// Every single candidate action produces human-readable `UtilityFactor` breakdowns so the
/// Observability Console can explain *why* the digital human chose action A over B.
@MainActor
public final class UtilityAICognitionAdapter: CognitionAdapter {
  public let adapterId = "cognition.system1.utility_ai"
  public let displayName = "效用打分快脑（Utility AI）"
  public private(set) var health: AdapterHealth = .active

  private var lastDecisionSummary: String = "等待首次效用评估"
  private var evaluationCount: Int = 0

  public init() {}

  public func evaluate(context: CognitionContext) -> CognitionDecision {
    evaluationCount += 1
    let traceId = String(UUID().uuidString.prefix(8)).lowercased()
    let lively = (context.initiativeLevel == .balanced || context.initiativeLevel == .custom)
    let silent = (context.initiativeLevel == .silent)

    var candidates: [CandidateUtilityScore] = []

    // 1. 原地守候 (`idle.front`)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "守候基线", delta: lively ? 30 : 42, reason: lively ? "搭话模式保持基础沉稳" : "偷瞄模式偏向安静陪伴"),
      ]
      if context.affect.energy < 40 {
        let bonus = (40 - context.affect.energy) * 0.85
        factors.append(UtilityFactor(label: "低精力休整", delta: bonus, reason: "精力仅 \(Int(round(context.affect.energy)))，需要原地回血"))
      }
      if context.world.appCategory == .coding || context.world.appCategory == .writing {
        factors.append(UtilityFactor(label: "工作场景降噪", delta: 10, reason: "你在\(context.world.appSceneLabel)，降低打扰"))
      }
      if context.world.dayPhase == .lateNight {
        factors.append(UtilityFactor(label: "深夜静谧", delta: 14, reason: "深夜时段更偏向安静陪伴"))
      }
      if context.affect.boredom > 65 {
        let pen = -(context.affect.boredom - 65) * 0.45
        factors.append(UtilityFactor(label: "坐不住减分", delta: pen, reason: "无聊值达 \(Int(round(context.affect.boredom)))"))
      }
      if context.memory.hasActiveKind("rapid_poke") {
        factors.append(UtilityFactor(label: "连戳小脾气", delta: 12, reason: "刚被连续戳了好几下，先站稳观望"))
      }
      let total = Self.sum(factors)
      candidates.append(CandidateUtilityScore(
        actionId: "idle.front",
        label: "原地守候",
        intentId: "idle.front",
        totalScore: total,
        isBlocked: false,
        factors: factors,
        recommendedHoldSeconds: 0,
        spatialPreference: .keepCurrent
      ))
    }

    // 2. 窗沿托腮发呆 (`sit.ledge` — Pure 60fps Pool flagship companionship posture!)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "静坐陪伴基线", delta: 30, reason: "默认安静托腮发呆陪伴"),
      ]
      if context.world.appCategory == .coding || context.world.appCategory == .writing {
        factors.append(UtilityFactor(label: "陪工托腮发呆", delta: 20, reason: "你在\(context.world.appSceneLabel)，乖乖坐窗沿托腮陪着你"))
      }
      if context.isCurrentlyPerchedOnWindow {
        factors.append(UtilityFactor(label: "已在窗沿可直坐", delta: 20, reason: "正站在窗口顶沿，顺势落座垂脚最自然"))
      } else if context.world.frontmostWindow != nil && !(context.world.frontmostWindow?.isFullscreen ?? true) {
        factors.append(UtilityFactor(label: "发现可落座窗沿", delta: 14, reason: "前方有可见普通窗口，可以一跃坐到窗顶陪你"))
      }
      if context.affect.boredom >= 22 && context.affect.boredom <= 78 {
        factors.append(UtilityFactor(label: "放空发散", delta: 10, reason: "有点空闲，托腮发会儿呆"))
      }
      if context.memory.hasActiveKind("recent_sit_ledge") {
        let rem = context.memory.remainingSeconds(forKind: "recent_sit_ledge", nowMs: context.nowMs)
        factors.append(UtilityFactor(label: "刚发呆完轮换", delta: -14, reason: "刚托腮发过呆（冷却剩 \(rem)s），稍后可再坐"))
      }
      if context.currentIntent == "sit.ledge" {
        factors.append(UtilityFactor(label: "已在发呆防重复", delta: -18, reason: "当前已经在窗沿托腮坐着"))
      }
      let blocked = silent || context.focusProtected
      let reason = silent ? "打盹模式" : context.focusBlockReason
      candidates.append(CandidateUtilityScore(
        actionId: "sit.ledge",
        label: "窗沿托腮发呆",
        intentId: "sit.ledge",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blocked ? (reason ?? "静默保护") : nil,
        factors: factors,
        recommendedHoldSeconds: 18,
        spatialPreference: .preferWindowTop
      ))
    }

    // 2.2 窗边暗中观察 (`peek.edge` — Plan A 3D-Overlap Floating-Window Peeking, bounded ~10s observation cycle!)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "暗中观察好奇心", delta: lively ? 22 : 26, reason: lively ? "有点好奇你在忙什么，想贴窗边瞄一眼" : "偷瞄模式偏爱安静探头瞄一眼"),
      ]
      if context.world.appCategory == .coding || context.world.appCategory == .writing {
        factors.append(UtilityFactor(label: "围观工作现场", delta: 16, reason: "你在\(context.world.appSceneLabel)，忍不住从窗边偷瞄一眼"))
      }
      if context.world.frontmostWindow != nil && !(context.world.frontmostWindow?.isFullscreen ?? true) {
        factors.append(UtilityFactor(label: "发现可贴边悬浮窗", delta: 14, reason: "前方有普通悬浮窗，刚好三指搭边探头"))
      } else {
        factors.append(UtilityFactor(label: "无明显悬浮窗", delta: -14, reason: "缺少非全屏窗口可贴边，暂缓探头"))
      }
      if context.affect.boredom >= 24 && context.affect.boredom <= 68 {
        factors.append(UtilityFactor(label: "轻度好奇驱力", delta: 8, reason: "有点空闲，探个头侦察一下"))
      }
      if context.memory.hasActiveKind("recent_peek") {
        let rem = context.memory.remainingSeconds(forKind: "recent_peek", nowMs: context.nowMs)
        factors.append(UtilityFactor(label: "刚偷瞄完冷却", delta: -36, reason: "刚从窗边瞄过（冷却剩 \(rem)s），保持稀缺感"))
      }
      if context.currentIntent == "peek.edge" {
        factors.append(UtilityFactor(label: "已在偷瞄防重复", delta: -24, reason: "当前已经在窗边探头"))
      }
      let blocked = silent || context.focusProtected
      let reason = silent ? "打盹模式" : context.focusBlockReason
      candidates.append(CandidateUtilityScore(
        actionId: "peek.edge",
        label: "窗边偷瞄",
        intentId: "peek.edge",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blocked ? (reason ?? "静默保护") : nil,
        factors: factors,
        recommendedHoldSeconds: 10,
        spatialPreference: .keepCurrent
      ))
    }

    // 2.5 日常自由闲逛 (`walk.normal` — Pure 60fps Pool 3/4 chill half-lidded patrol stroll!)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "日常溜达基线", delta: lively ? 28 : 16, reason: lively ? "搭话模式喜欢随性挪窝散步" : "偷瞄模式偶尔轻步换个地儿"),
        UtilityFactor(label: "轻度活动驱力", delta: context.affect.boredom * 0.65, reason: "无聊值 \(Int(round(context.affect.boredom)))，坐久了想活动下"),
      ]
      if context.affect.energy >= 45 {
        factors.append(UtilityFactor(label: "体力够用", delta: (context.affect.energy - 40) * 0.28, reason: "精力 \(Int(round(context.affect.energy)))，适合慢悠悠晃两步"))
      } else if context.affect.energy < 30 {
        factors.append(UtilityFactor(label: "精力偏低", delta: -24, reason: "有点懒得动弹"))
      }
      if context.memory.hasActiveKind("recent_patrol") {
        let rem = context.memory.remainingSeconds(forKind: "recent_patrol", nowMs: context.nowMs)
        factors.append(UtilityFactor(label: "刚溜达完冷却", delta: -34, reason: "刚巡视完（记忆剩 \(rem)s），先歇会儿"))
      }
      if context.world.dayPhase == .lateNight {
        factors.append(UtilityFactor(label: "深夜放缓", delta: -10, reason: "深夜少走动多安静陪工"))
      }
      var blocked = false
      var blockReason: String? = nil
      if silent {
        blocked = true; blockReason = "打盹模式"
      } else if context.focusProtected {
        blocked = true; blockReason = context.focusBlockReason ?? "专注保护"
      } else if !context.allowPatrol {
        blocked = true; blockReason = "规则已关闭主动走动"
      }
      candidates.append(CandidateUtilityScore(
        actionId: "walk.normal",
        label: "自然闲逛溜达",
        intentId: "walk.normal",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blockReason,
        factors: factors,
        recommendedHoldSeconds: 15,
        spatialPreference: .keepCurrent
      ))
    }

    // 2.7 臭屁拽步巡逻 (`walk.strut` — 60fps Jerry-swagger high-knee territory patrol!)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "拽步气场基线", delta: lively ? 20 : 10, reason: lively ? "搭话模式心情好时忍不住臭屁溜两圈" : "偷瞄模式偶尔高傲巡视"),
      ]
      if context.affect.mood >= 76 {
        factors.append(UtilityFactor(label: "得意驱动", delta: (context.affect.mood - 55) * 1.15, reason: "心情 \(Int(round(context.affect.mood)))，想迈着六亲不认的步子巡街"))
      } else if context.affect.mood < 45 {
        factors.append(UtilityFactor(label: "兴致不足", delta: -22, reason: "心情偏低，懒得摆气场"))
      }
      if context.affect.boredom >= 25 {
        factors.append(UtilityFactor(label: "坐不住巡街", delta: (context.affect.boredom - 20) * 0.35, reason: "无聊值 \(Int(round(context.affect.boredom)))，起来大摇大摆转一圈"))
      }
      if context.affect.energy >= 52 {
        factors.append(UtilityFactor(label: "体力充沛", delta: (context.affect.energy - 48) * 0.28, reason: "精力 \(Int(round(context.affect.energy)))，高抬膝完全不虚"))
      } else if context.affect.energy < 38 {
        factors.append(UtilityFactor(label: "精力偏低", delta: -26, reason: "电量不够迈大步"))
      }
      if context.affect.satiety < 25 {
        factors.append(UtilityFactor(label: "饿着肚子懒得臭屁", delta: -14, reason: "饱食仅剩 \(Int(round(context.affect.satiety)))，先填肚子再巡街"))
      }
      if context.memory.hasActiveKind("recent_patrol") {
        let rem = context.memory.remainingSeconds(forKind: "recent_patrol", nowMs: context.nowMs)
        factors.append(UtilityFactor(label: "刚巡逻完冷却", delta: -38, reason: "刚巡街过（记忆剩 \(rem)s），保持松弛感"))
      }
      if context.world.dayPhase == .lateNight {
        factors.append(UtilityFactor(label: "深夜收敛", delta: -14, reason: "深夜不吵闹"))
      }
      var blocked = false
      var blockReason: String? = nil
      if silent {
        blocked = true; blockReason = "打盹模式"
      } else if context.focusProtected {
        blocked = true; blockReason = context.focusBlockReason ?? "专注保护"
      } else if !context.allowPatrol {
        blocked = true; blockReason = "规则已关闭主动走动"
      }
      candidates.append(CandidateUtilityScore(
        actionId: "walk.strut",
        label: "臭屁拽步巡逻",
        intentId: "walk.strut",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blockReason,
        factors: factors,
        recommendedHoldSeconds: 12,
        spatialPreference: .keepCurrent
      ))
    }

    // 2.8 招牌左右顶胯舞 (`dance.hip` — 60fps deadpan-face rhythmic hip-bump outburst!)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "安全区整活基线", delta: lively ? 16 : 6, reason: lively ? "确认安全就想抽象扭两拍" : "偷瞄模式极克制整活"),
      ]
      if context.affect.mood >= 78 {
        factors.append(UtilityFactor(label: "上头好心情", delta: (context.affect.mood - 58) * 1.1, reason: "心情 \(Int(round(context.affect.mood)))，淡人面具下胯已经先动了"))
      } else if context.affect.mood < 48 {
        factors.append(UtilityFactor(label: "情绪未到位", delta: -24, reason: "心情还没嗨到顶胯"))
      }
      if context.affect.boredom >= 42 {
        factors.append(UtilityFactor(label: "抽象解压驱力", delta: (context.affect.boredom - 35) * 1.05, reason: "无聊值 \(Int(round(context.affect.boredom)))，扭两拍把内耗顶飞"))
      }
      if context.affect.energy >= 54 {
        factors.append(UtilityFactor(label: "节奏体力在线", delta: 10, reason: "精力充足，拍子稳稳拿捏"))
      } else if context.affect.energy < 40 {
        factors.append(UtilityFactor(label: "电量偏低", delta: -26, reason: "跳不动，先回血"))
      }
      if context.memory.hasActiveKind("user_returned") || context.world.userPresence == .justReturned {
        factors.append(UtilityFactor(label: "久离迎客舞", delta: 18, reason: "你刚回到电脑前，用顶胯舞默默迎客"))
      }
      if context.memory.hasActiveKind("recent_dance") {
        let rem = context.memory.remainingSeconds(forKind: "recent_dance", nowMs: context.nowMs)
        factors.append(UtilityFactor(label: "刚跳完冷却", delta: -44, reason: "刚扭完顶胯舞（冷却剩 \(rem)s），保留彩蛋稀缺感"))
      }
      if context.world.dayPhase == .lateNight {
        factors.append(UtilityFactor(label: "深夜克制", delta: -18, reason: "深夜不蹦迪"))
      }
      var blocked = false
      var blockReason: String? = nil
      if silent {
        blocked = true; blockReason = "打盹模式"
      } else if context.focusProtected {
        blocked = true; blockReason = context.focusBlockReason ?? "专注保护"
      } else if !context.allowDance {
        blocked = true; blockReason = "规则已关闭高光彩蛋"
      }
      candidates.append(CandidateUtilityScore(
        actionId: "dance.hip",
        label: "左右顶胯舞",
        intentId: "dance.hip",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blockReason,
        factors: factors,
        recommendedHoldSeconds: 10,
        spatialPreference: .keepCurrent
      ))
    }

    // 3. 雨中漫步放飞 (`action.rain_walk` — Pure 60fps Pool single-pass abstract outburst!)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "抽象发癫基线", delta: lively ? 18 : 10, reason: lively ? "搭话模式偶尔想放飞跑一圈" : "偷瞄模式克制触发"),
        UtilityFactor(label: "无聊驱动", delta: context.affect.boredom * 0.72, reason: "无聊值 \(Int(round(context.affect.boredom))) 憋不住想跑两步"),
      ]
      if context.affect.energy >= 55 {
        factors.append(UtilityFactor(label: "精力充沛", delta: (context.affect.energy - 50) * 0.35, reason: "精力 \(Int(round(context.affect.energy))) 跑得动"))
      } else if context.affect.energy < 35 {
        factors.append(UtilityFactor(label: "精力不足", delta: -28, reason: "精力偏低，不适合折腾"))
      }
      if context.memory.hasActiveKind("recent_patrol") || context.memory.hasActiveKind("recent_rain_walk") {
        let rem = max(
          context.memory.remainingSeconds(forKind: "recent_patrol", nowMs: context.nowMs),
          context.memory.remainingSeconds(forKind: "recent_rain_walk", nowMs: context.nowMs)
        )
        factors.append(UtilityFactor(label: "刚跑完冷却", delta: -38, reason: "刚放飞过（记忆剩 \(rem)s），保持稀缺反差"))
      }
      if context.world.dayPhase == .lateNight {
        factors.append(UtilityFactor(label: "深夜克制", delta: -14, reason: "深夜减少大幅晃动"))
      }
      var blocked = false
      var blockReason: String? = nil
      if silent {
        blocked = true; blockReason = "打盹模式"
      } else if context.focusProtected {
        blocked = true; blockReason = context.focusBlockReason ?? "专注保护"
      } else if !context.allowPatrol {
        blocked = true; blockReason = "规则已关闭主动走动"
      }
      candidates.append(CandidateUtilityScore(
        actionId: "action.rain_walk",
        label: "雨中漫步放飞",
        intentId: "action.rain_walk",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blockReason,
        factors: factors,
        recommendedHoldSeconds: 0,
        spatialPreference: .keepCurrent
      ))
    }

    // 4. 开心大笑迎客 (`emotion.laugh` / `emotion.happy` — Pure 60fps Pool joyful burst!)
    do {
      let useLaugh = context.affect.mood >= 82 || context.world.userPresence == .justReturned
      let chosenIntent = useLaugh ? "emotion.laugh" : "emotion.happy"
      let chosenLabel = useLaugh ? "卸防大笑打滚" : "开心展颜微笑"
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "好心情彩蛋基线", delta: lively ? 10 : 4, reason: "高光情绪反差"),
      ]
      if context.affect.mood >= 72 {
        factors.append(UtilityFactor(label: "好心情驱动", delta: (context.affect.mood - 65) * 1.15, reason: "心情高达 \(Int(round(context.affect.mood)))，藏不住笑意"))
      } else if context.affect.mood < 50 {
        factors.append(UtilityFactor(label: "情绪不高", delta: -24, reason: "心情还没到乐出来的程度"))
      }
      if context.affect.energy >= 60 {
        factors.append(UtilityFactor(label: "精力在线", delta: 12, reason: "精力充足"))
      } else {
        factors.append(UtilityFactor(label: "体能偏低", delta: -20, reason: "先省省体力"))
      }
      if context.memory.hasActiveKind("user_returned") || context.world.userPresence == .justReturned {
        factors.append(UtilityFactor(label: "久离迎客", delta: 38, reason: "检测到你刚回来，藏不住开心迎上来！"))
      }
      if context.memory.hasActiveKind("recent_dance") || context.memory.hasActiveKind("recent_joy") {
        let rem = max(
          context.memory.remainingSeconds(forKind: "recent_dance", nowMs: context.nowMs),
          context.memory.remainingSeconds(forKind: "recent_joy", nowMs: context.nowMs)
        )
        factors.append(UtilityFactor(label: "刚乐完冷却", delta: -40, reason: "刚开心过（记忆剩 \(rem)s），保持克制"))
      }
      var blocked = false
      var blockReason: String? = nil
      if silent {
        blocked = true; blockReason = "打盹模式"
      } else if context.focusProtected {
        blocked = true; blockReason = context.focusBlockReason ?? "专注保护"
      } else if !context.allowDance {
        blocked = true; blockReason = "规则已关闭高光彩蛋"
      }
      candidates.append(CandidateUtilityScore(
        actionId: chosenIntent,
        label: chosenLabel,
        intentId: chosenIntent,
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blockReason,
        factors: factors,
        recommendedHoldSeconds: 0,
        spatialPreference: .keepCurrent
      ))
    }

    // 4b. 开心轻笑互动 (`emotion.happy` — TikTok Path A 60fps signature warm smile!)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "轻盈回应基线", delta: 14, reason: "克制又温柔的日常微互动"),
      ]
      if context.affect.affection >= 65 && context.affect.mood >= 62 {
        factors.append(UtilityFactor(label: "悄悄开心", delta: 14, reason: "亲密度与心情都不错，忍不住傲娇笑一下"))
      }
      if context.memory.hasActiveKind("recent_joy") {
        factors.append(UtilityFactor(label: "刚笑过冷却", delta: -32, reason: "刚开心过，先安静待一会儿"))
      }
      let blocked = silent || context.focusProtected
      let reason = silent ? "打盹模式" : context.focusBlockReason
      candidates.append(CandidateUtilityScore(
        actionId: "emotion.happy",
        label: "开心展颜微笑",
        intentId: "emotion.happy",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blocked ? (reason ?? "静默保护") : nil,
        factors: factors,
        recommendedHoldSeconds: 0,
        spatialPreference: .keepCurrent
      ))
    }

    // 5. 跳上窗口顶边陪伴 (`perch.window`)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "空间靠近基线", delta: 20, reason: "贴近当前工作窗口陪伴"),
      ]
      if context.canPerchOnWindowNow && !context.isCurrentlyPerchedOnWindow {
        factors.append(UtilityFactor(label: "窗顶可落脚", delta: 28, reason: "「\(context.world.frontmostAppName)」顶边平整且空间充足"))
      }
      if context.affect.affection >= 55 {
        factors.append(UtilityFactor(label: "亲密贴贴", delta: (context.affect.affection - 45) * 0.45, reason: "亲密度 \(Int(round(context.affect.affection))) 想凑近陪你"))
      }
      if context.affect.boredom >= 45 {
        factors.append(UtilityFactor(label: "换个视野", delta: 12, reason: "换到窗口顶边透透气"))
      }
      if context.isCurrentlyPerchedOnWindow {
        factors.append(UtilityFactor(label: "已在窗顶", delta: -35, reason: "当前已经站在前台窗口顶边"))
      }
      if context.memory.hasActiveKind("window_detached_cooldown") {
        let rem = context.memory.remainingSeconds(forKind: "window_detached_cooldown", nowMs: context.nowMs)
        factors.append(UtilityFactor(label: "刚被拖下冷却", delta: -50, reason: "刚被手动拖回桌面（冷却剩 \(rem)s）"))
      }

      var blocked = false
      var blockReason: String? = nil
      if silent {
        blocked = true; blockReason = "打盹模式"
      } else if context.focusProtected {
        blocked = true; blockReason = context.focusBlockReason ?? "专注保护"
      } else if !context.windowPerchEnabled {
        blocked = true; blockReason = "未开启窗顶吸附"
      } else if !context.canPerchOnWindowNow {
        blocked = true; blockReason = context.windowPerchRejectReason ?? "当前无合适窗顶"
      } else if context.isCurrentlyPerchedOnWindow {
        blocked = true; blockReason = "已在窗口顶边"
      }

      candidates.append(CandidateUtilityScore(
        actionId: "perch.window",
        label: "站上窗口顶边",
        intentId: "idle.front",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blockReason,
        factors: factors,
        recommendedHoldSeconds: 0,
        spatialPreference: .preferWindowTop
      ))
    }

    // 6. 馋嘴讨食 (`beg.food` — Slice 2 metabolism closed loop, zero nagging!)
    do {
      var factors: [UtilityFactor] = []
      if context.affect.satiety < 30 {
        let hungerPull = (35.0 - context.affect.satiety) * 2.5 + (lively ? 38.0 : 28.0)
        factors.append(UtilityFactor(label: "饥饿馋嘴驱动", delta: hungerPull, reason: "饱食仅剩 \(Int(round(context.affect.satiety)))，想讨点小零食"))
      } else {
        factors.append(UtilityFactor(label: "饱腹安静", delta: 8, reason: "饱食 \(Int(round(context.affect.satiety))) 充足，不需要讨食"))
      }
      if context.memory.hasActiveKind("recent_beg_food") {
        let rem = context.memory.remainingSeconds(forKind: "recent_beg_food", nowMs: context.nowMs)
        factors.append(UtilityFactor(label: "礼貌间隔冷却", delta: -42, reason: "刚讨过食（剩 \(rem)s），避免反复催饭"))
      }
      if context.world.appCategory == .coding || context.world.appCategory == .writing {
        factors.append(UtilityFactor(label: "工作礼貌降噪", delta: -8, reason: "你在\(context.world.appSceneLabel)，轻声撒娇不打扰"))
      }

      var blocked = false
      var blockReason: String? = nil
      if silent {
        blocked = true; blockReason = "打盹模式"
      } else if context.focusProtected {
        blocked = true; blockReason = context.focusBlockReason ?? "专注保护"
      } else if !context.feedingEnabled {
        blocked = true; blockReason = "喂食模块已停用"
      }

      candidates.append(CandidateUtilityScore(
        actionId: "beg.food",
        label: "馋嘴讨食",
        intentId: "idle.front",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blockReason,
        factors: factors,
        recommendedHoldSeconds: 0,
        spatialPreference: .keepCurrent
      ))
    }

    // 7. 坐地打盹 (`sleep.prone` — Pure 60fps Pool biologically grounded seated floor doze!)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "打盹基线", delta: 10, reason: "平常保持清醒，困倦或深夜时才坐地补觉"),
      ]
      if context.affect.energy < 36 {
        let bonus = (40.0 - context.affect.energy) * 1.9 + 24.0
        factors.append(UtilityFactor(label: "低精力犯困", delta: bonus, reason: "精力仅剩 \(Int(round(context.affect.energy)))，坐地眯一会儿充电"))
      } else if context.affect.energy < 52 {
        factors.append(UtilityFactor(label: "轻度困意", delta: 14, reason: "精力偏低，有点想打盹"))
      }
      if context.world.dayPhase == .lateNight {
        factors.append(UtilityFactor(label: "深夜打盹倾向", delta: 24, reason: "深夜安静时段，坐地打个盹不打扰你"))
      }
      if context.world.userPresence == .away || context.world.userPresence == .idle {
        factors.append(UtilityFactor(label: "主人暂离补觉", delta: 18, reason: "你暂时离开桌面，先坐地偷眯一会儿"))
      }
      if context.memory.hasActiveKind("recent_sleep") {
        let rem = context.memory.remainingSeconds(forKind: "recent_sleep", nowMs: context.nowMs)
        factors.append(UtilityFactor(label: "刚睡醒冷却", delta: -42, reason: "刚睡醒不久（剩 \(rem)s），先精神一会儿"))
      }
      if context.currentIntent == "sleep.prone" {
        factors.append(UtilityFactor(label: "已在打盹", delta: -24, reason: "当前已经在坐地打盹"))
      }
      let blocked = silent || context.focusProtected
      let reason = silent ? "打盹模式" : context.focusBlockReason
      let hold = (context.world.dayPhase == .lateNight || context.affect.energy < 30) ? 240 : 65
      candidates.append(CandidateUtilityScore(
        actionId: "sleep.prone",
        label: "坐地打盹",
        intentId: "sleep.prone",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blocked ? (reason ?? "静默保护") : nil,
        factors: factors,
        recommendedHoldSeconds: hold,
        spatialPreference: .keepCurrent
      ))
    }

    // 8. 委屈抱肚 (`emotion.grievance` — Rare dramatic state, strictly gated by low mood / sustained spam & 4m cooldown!)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "情绪克制基线", delta: 2, reason: "平时淡定松弛，极少轻易触发委屈抱肚"),
      ]
      if context.affect.mood < 30 {
        let bonus = (34.0 - context.affect.mood) * 1.9 + 18.0
        factors.append(UtilityFactor(label: "心情极低委屈", delta: bonus, reason: "心情跌至 \(Int(round(context.affect.mood)))，想抱肚偷瞄等你哄"))
      }
      if context.memory.hasActiveKind("rapid_poke") && context.memory.rapidPokeCount >= 6 {
        factors.append(UtilityFactor(label: "高频连戳委屈", delta: 28, reason: "短时被连戳 \(context.memory.rapidPokeCount) 下，肚皮都快被戳扁了"))
      }
      let inGrievanceCooldown = context.memory.hasActiveKind("recent_grievance")
      let grievanceCooldownRem = inGrievanceCooldown ? context.memory.remainingSeconds(forKind: "recent_grievance", nowMs: context.nowMs) : 0
      if inGrievanceCooldown {
        factors.append(UtilityFactor(label: "刚哄好冷却", delta: -80, reason: "刚委屈过（冷却剩 \(grievanceCooldownRem)s），保持淡定不内耗"))
      }
      let blocked = silent || context.focusProtected || inGrievanceCooldown
      let reason: String? = silent
        ? "打盹模式"
        : (context.focusProtected ? (context.focusBlockReason ?? "静默保护") : (inGrievanceCooldown ? "委屈冷却期内（剩 \(grievanceCooldownRem)s）" : nil))
      if context.memory.hasActiveKind("recent_grievance") {
        // already handled below
      }
      candidates.append(CandidateUtilityScore(
        actionId: "emotion.grievance",
        label: "委屈抱肚",
        intentId: "emotion.grievance",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blocked ? (reason ?? "静默保护") : nil,
        factors: factors,
        recommendedHoldSeconds: 22,
        spatialPreference: .keepCurrent
      ))
    }

    // 9. 安全区高光大舞 (`dance.spotlight` — Rare celebratory music performance in lively mode, 30m cooldown!)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "稀缺大舞基线", delta: lively ? 10 : -10, reason: lively ? "搭话模式心情拉满时偶发高光整活" : "偷瞄模式不主动开大舞"),
      ]
      if context.affect.mood >= 86 {
        factors.append(UtilityFactor(label: "心情爆棚", delta: (context.affect.mood - 70) * 1.45, reason: "心情高达 \(Int(round(context.affect.mood)))，忍不住来段整活大秀"))
      } else {
        factors.append(UtilityFactor(label: "兴致未拉满", delta: -28, reason: "大舞只留给心情 ≥86 的真正高光时刻"))
      }
      if context.affect.energy >= 62 {
        factors.append(UtilityFactor(label: "体力充沛", delta: 12, reason: "精力充足，撑得住整支编舞"))
      } else {
        factors.append(UtilityFactor(label: "电量不足", delta: -24, reason: "精力不够跳完整支舞"))
      }
      if context.memory.hasActiveKind("user_returned") || context.world.userPresence == .justReturned {
        factors.append(UtilityFactor(label: "重逢开演", delta: 22, reason: "你刚回来，用一支珍藏舞迎客"))
      }
      if context.memory.hasActiveKind("recent_music_dance") || context.memory.hasActiveKind("recent_dance") {
        let rem = max(
          context.memory.remainingSeconds(forKind: "recent_music_dance", nowMs: context.nowMs),
          context.memory.remainingSeconds(forKind: "recent_dance", nowMs: context.nowMs)
        )
        factors.append(UtilityFactor(label: "大舞长冷却", delta: -60, reason: "刚跳过大舞（冷却剩 \(rem)s），保持稀缺惊喜感"))
      }
      if context.world.dayPhase == .lateNight || context.world.appCategory == .coding || context.world.appCategory == .writing {
        factors.append(UtilityFactor(label: "专注/深夜收敛", delta: -26, reason: "工作专注或深夜时段不突然开大舞"))
      }
      let cooling = context.memory.hasActiveKind("recent_music_dance")
      var blocked = false
      var blockReason: String? = nil
      if silent || !lively {
        blocked = true; blockReason = silent ? "打盹模式" : "仅搭话模式偶发"
      } else if context.focusProtected {
        blocked = true; blockReason = context.focusBlockReason ?? "专注保护"
      } else if !context.allowDance {
        blocked = true; blockReason = "规则已关闭主动热舞"
      } else if cooling {
        blocked = true; blockReason = "大舞 30 分钟冷却中"
      }
      candidates.append(CandidateUtilityScore(
        actionId: "dance.spotlight",
        label: "高光音乐大舞",
        intentId: "dance.hip",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blockReason,
        factors: factors,
        recommendedHoldSeconds: 0,
        spatialPreference: .keepCurrent
      ))
    }

    // 10. 桌面托腮发呆/放松小戏 (`pose.chin_rest_companion` — rotates stand/squat/prone/cheek-rest naturally)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "日常托腮基线", delta: lively ? 24 : 18, reason: "工作陪伴或午后放空时自然换个托腮姿势"),
      ]
      if context.world.appCategory == .coding || context.world.appCategory == .writing {
        factors.append(UtilityFactor(label: "陪工托腮专注", delta: 18, reason: "你在\(context.world.appSceneLabel)，乖乖托腮在旁边思考陪伴"))
      }
      if context.affect.boredom >= 25 && context.affect.boredom <= 72 {
        factors.append(UtilityFactor(label: "微无聊放空", delta: 12, reason: "无聊值 \(Int(round(context.affect.boredom)))，换个托腮姿势放空一会儿"))
      }
      if context.affect.mood >= 55 && context.affect.energy >= 40 {
        factors.append(UtilityFactor(label: "轻松好状态", delta: 8, reason: "状态松弛，适合静静托腮"))
      }
      if context.memory.hasActiveKind("recent_expansion_pose") {
        let rem = context.memory.remainingSeconds(forKind: "recent_expansion_pose", nowMs: context.nowMs)
        factors.append(UtilityFactor(label: "刚演完招牌姿势冷却", delta: -42, reason: "刚摆过名场面姿势（剩 \(rem)s），保持新鲜感"))
      }
      let blocked = silent || context.focusProtected
      let reason = silent ? "打盹模式" : context.focusBlockReason
      let chosenPose: String
      if context.world.appCategory == .coding || context.world.appCategory == .writing {
        chosenPose = "pose.chin_rest_stand"
      } else if context.affect.mood >= 76 {
        chosenPose = "pose.cheek_rest"
      } else if context.affect.energy < 55 {
        chosenPose = "pose.chin_rest_prone"
      } else {
        chosenPose = "pose.chin_rest_squat"
      }
      candidates.append(CandidateUtilityScore(
        actionId: "pose.chin_rest_companion",
        label: "托腮放空小戏",
        intentId: chosenPose,
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blocked ? (reason ?? "静默保护") : nil,
        factors: factors,
        recommendedHoldSeconds: 0,
        spatialPreference: .keepCurrent
      ))
    }

    // 11. 功夫热身小戏 (`pose.martial_warmup` — rotates kungfu/shadow_box/high_kick/green_gloves when energetic!)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "功夫解压基线", delta: lively ? 16 : 6, reason: "精力充沛又坐不住时原地来一套功夫热身"),
      ]
      if context.affect.energy >= 66 {
        factors.append(UtilityFactor(label: "元气爆棚", delta: (context.affect.energy - 58) * 0.85, reason: "精力高达 \(Int(round(context.affect.energy)))，手痒想打一套拳"))
      } else {
        factors.append(UtilityFactor(label: "电量偏低", delta: -24, reason: "精力不够打功夫"))
      }
      if context.affect.boredom >= 42 {
        factors.append(UtilityFactor(label: "坐不住活动筋骨", delta: (context.affect.boredom - 35) * 0.75, reason: "无聊值 \(Int(round(context.affect.boredom)))，打套空气拳解解压"))
      }
      if context.memory.hasActiveKind("recent_expansion_pose") {
        let rem = context.memory.remainingSeconds(forKind: "recent_expansion_pose", nowMs: context.nowMs)
        factors.append(UtilityFactor(label: "名场面冷却", delta: -44, reason: "刚摆过招牌姿势（剩 \(rem)s）"))
      }
      if context.world.dayPhase == .lateNight {
        factors.append(UtilityFactor(label: "深夜克制", delta: -20, reason: "深夜不挥拳打扰"))
      }
      let blocked = silent || context.focusProtected || !context.allowDance
      let reason = silent ? "打盹模式" : (context.focusProtected ? context.focusBlockReason : "规则已关闭高光整活")
      candidates.append(CandidateUtilityScore(
        actionId: "pose.martial_warmup",
        label: "功夫热身小戏",
        intentId: context.affect.mood >= 78 ? "pose.green_gloves" : "pose.kungfu",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blocked ? (reason ?? "静默保护") : nil,
        factors: factors,
        recommendedHoldSeconds: 0,
        spatialPreference: .keepCurrent
      ))
    }

    // 12. 傲娇小脾气 (`pose.tsundere_mood` — arms_crossed / finger_wag / defiance when bored & ignored)
    do {
      var factors: [UtilityFactor] = [
        UtilityFactor(label: "傲娇求关注基线", delta: lively ? 10 : 4, reason: "太久没搭理时会抱臂撇嘴或以下犯上求关注"),
      ]
      if context.affect.boredom >= 58 {
        factors.append(UtilityFactor(label: "冷落小情绪", delta: (context.affect.boredom - 46) * 1.15, reason: "无聊值 \(Int(round(context.affect.boredom)))，抱臂生闷气暗示你理理我"))
      }
      if context.affect.mood < 52 && context.affect.mood >= 32 {
        factors.append(UtilityFactor(label: "嘴硬傲娇", delta: 18, reason: "心情略低但嘴硬不认输，摆个傲娇姿势"))
      }
      if context.memory.hasActiveKind("recent_expansion_pose") {
        let rem = context.memory.remainingSeconds(forKind: "recent_expansion_pose", nowMs: context.nowMs)
        factors.append(UtilityFactor(label: "名场面冷却", delta: -46, reason: "刚耍完小脾气（剩 \(rem)s），保持克制"))
      }
      let blocked = silent || context.focusProtected
      let reason = silent ? "打盹模式" : context.focusBlockReason
      candidates.append(CandidateUtilityScore(
        actionId: "pose.tsundere_mood",
        label: "傲娇抱臂求关注",
        intentId: context.affect.mood < 50 ? "pose.arms_crossed" : "pose.defiance",
        totalScore: Self.sum(factors),
        isBlocked: blocked,
        blockReason: blocked ? (reason ?? "静默保护") : nil,
        factors: factors,
        recommendedHoldSeconds: 0,
        spatialPreference: .keepCurrent
      ))
    }

    // Sort: unblocked highest score first, then blocked by descending score
    candidates.sort { lhs, rhs in
      if lhs.isBlocked != rhs.isBlocked {
        return !lhs.isBlocked
      }
      if abs(lhs.totalScore - rhs.totalScore) > 0.05 {
        return lhs.totalScore > rhs.totalScore
      }
      return lhs.actionId < rhs.actionId
    }

    if silent || context.focusProtected {
      let reason = silent ? "打盹模式（安静陪伴）" : (context.focusBlockReason ?? "专注保护拦截")
      let summary = "受「\(reason)」约束，保持原地静默守候"
      lastDecisionSummary = summary
      return CognitionDecision(
        traceId: traceId,
        adapterId: adapterId,
        adapterName: displayName,
        chosenAction: candidates.first(where: { !$0.isBlocked }),
        candidates: candidates,
        summary: summary,
        wasBlocked: true,
        blockReason: reason,
        decidedAtMs: context.nowMs
      )
    }

    let winner = candidates.first(where: { !$0.isBlocked })
    let runnerUp = candidates.dropFirst().first(where: { !$0.isBlocked })
    let summary: String
    if let winner {
      let topDriver = winner.factors.max(by: { $0.delta < $1.delta })
      let driverText = topDriver.map { "受「\($0.label)」推动，" } ?? ""
      if let runnerUp {
        summary = "\(driverText)选定「\(winner.label)」(\(Int(round(winner.totalScore)))分 > \(runnerUp.label) \(Int(round(runnerUp.totalScore)))分)"
      } else {
        summary = "\(driverText)选定「\(winner.label)」(\(Int(round(winner.totalScore)))分)"
      }
    } else {
      summary = "无可用候选动作，保持待机"
    }
    lastDecisionSummary = summary

    return CognitionDecision(
      traceId: traceId,
      adapterId: adapterId,
      adapterName: displayName,
      chosenAction: winner,
      candidates: candidates,
      summary: summary,
      wasBlocked: false,
      decidedAtMs: context.nowMs
    )
  }

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .cognition,
      health: health,
      summary: lastDecisionSummary,
      metrics: [
        "累计评估": "\(evaluationCount) 次",
        "模式": "System 1 透明效用打分",
      ],
      updatedAtMs: nowMs
    )
  }

  private static func sum(_ factors: [UtilityFactor]) -> Double {
    max(0, min(100, factors.reduce(0.0) { $0 + $1.delta }))
  }
}

// MARK: - System 1 Swappable Alternate Brain: Quiet Guard Cognition Adapter

/// Ultra-low-disturbance swappable brain adapter proving real zero-restart cognition replacement.
@MainActor
public final class QuietGuardCognitionAdapter: CognitionAdapter {
  public let adapterId = "cognition.system1.quiet_guard"
  public let displayName = "静默守护快脑（低打扰）"
  public private(set) var health: AdapterHealth = .active

  private var lastDecisionSummary: String = "静默守护优先，仅在极度无聊或迎客时微动"
  private var evaluationCount: Int = 0

  public init() {}

  public func evaluate(context: CognitionContext) -> CognitionDecision {
    evaluationCount += 1
    let traceId = String(UUID().uuidString.prefix(8)).lowercased()
    let blockedGlobal = (context.initiativeLevel == .silent) || context.focusProtected
    let globalReason = (context.initiativeLevel == .silent) ? "打盹模式" : (context.focusBlockReason ?? "专注保护")

    var candidates: [CandidateUtilityScore] = [
      CandidateUtilityScore(
        actionId: "idle.front",
        label: "原地守候",
        intentId: "idle.front",
        totalScore: 76,
        isBlocked: false,
        factors: [
          UtilityFactor(label: "静默守护策略", delta: 76, reason: "此大脑适配器优先保持桌面零打扰"),
        ],
        recommendedHoldSeconds: 0
      ),
      CandidateUtilityScore(
        actionId: "sit.ledge",
        label: "发呆坐姿",
        intentId: "sit.ledge",
        totalScore: min(72, 26 + (context.affect.boredom > 70 ? (context.affect.boredom - 55) * 0.8 : 8) + (context.world.appCategory == .coding ? 10 : 0)),
        isBlocked: blockedGlobal,
        blockReason: blockedGlobal ? globalReason : nil,
        factors: [
          UtilityFactor(label: "轻度陪伴", delta: 26, reason: "无位移低噪坐姿"),
          UtilityFactor(label: "静坐陪伴唤起", delta: max(0, context.affect.boredom - 55) * 0.8, reason: "安静托腮发呆，绝不打断主线工作"),
        ],
        recommendedHoldSeconds: 18
      ),
      CandidateUtilityScore(
        actionId: "action.rain_walk",
        label: "雨中漫步",
        intentId: "action.rain_walk",
        totalScore: max(0, context.affect.boredom * 0.55 - 15),
        isBlocked: blockedGlobal || !context.allowPatrol,
        blockReason: blockedGlobal ? globalReason : (!context.allowPatrol ? "规则关闭" : nil),
        factors: [
          UtilityFactor(label: "静默抑制位移", delta: -15, reason: "低打扰大脑尽量不主动走动"),
          UtilityFactor(label: "极高无聊突破", delta: context.affect.boredom * 0.55, reason: "仅当无聊极高时才放飞散步一圈"),
        ],
        recommendedHoldSeconds: 0
      ),
      CandidateUtilityScore(
        actionId: "emotion.happy",
        label: "开心微笑",
        intentId: "emotion.happy",
        totalScore: context.memory.hasActiveKind("user_returned") ? 84 : 12,
        isBlocked: blockedGlobal || !context.allowDance,
        blockReason: blockedGlobal ? globalReason : (!context.allowDance ? "规则关闭" : nil),
        factors: [
          UtilityFactor(label: "迎客特例", delta: context.memory.hasActiveKind("user_returned") ? 84 : 12, reason: context.memory.hasActiveKind("user_returned") ? "主人久离归来轻笑欢迎" : "静默大脑平时保持克制留白"),
        ],
        recommendedHoldSeconds: 0
      ),
    ]

    candidates.sort { lhs, rhs in
      if lhs.isBlocked != rhs.isBlocked { return !lhs.isBlocked }
      return lhs.totalScore > rhs.totalScore
    }

    let winner = candidates.first(where: { !$0.isBlocked })
    let summary = blockedGlobal
      ? "受「\(globalReason)」拦截，静默守候"
      : "静默守护大脑选定「\(winner?.label ?? "原地守候")」(\(Int(round(winner?.totalScore ?? 76)))分)"
    lastDecisionSummary = summary

    return CognitionDecision(
      traceId: traceId,
      adapterId: adapterId,
      adapterName: displayName,
      chosenAction: winner,
      candidates: candidates,
      summary: summary,
      wasBlocked: blockedGlobal,
      blockReason: blockedGlobal ? globalReason : nil,
      decidedAtMs: context.nowMs
    )
  }

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .cognition,
      health: health,
      summary: lastDecisionSummary,
      metrics: [
        "累计评估": "\(evaluationCount) 次",
        "模式": "System 1 静默守护策略",
      ],
      updatedAtMs: nowMs
    )
  }
}

// MARK: - System 2 Reserved Extension Slot (Offline Standby)

@MainActor
public final class StubOfflineSlowBrainSlot: SlowBrainCognitionSlot {
  public let adapterId = "cognition.system2.llm_slot"
  public let displayName = "慢脑 AI 规划插槽（LLM / VLM）"
  public let isConfigured = false
  public let health: AdapterHealth = .standby

  public init() {}

  public func propose(context: CognitionContext) async -> SlowBrainSuggestion? {
    nil
  }

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .cognition,
      health: .standby,
      summary: "离线待命槽位（零网络调用，未来接入 LLM/VLM 时零改动挂载）",
      metrics: ["状态": "协议就绪 · 未接外部模型"],
      updatedAtMs: nowMs
    )
  }
}
