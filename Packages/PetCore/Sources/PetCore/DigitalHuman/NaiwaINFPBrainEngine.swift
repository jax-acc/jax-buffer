import Foundation

// MARK: - Zero Gate #0 · True-Source Action Whitelist & INFP Naiwa Soul Engine

/// Strictly verified & color-unified 11-state 60fps Pure Living Pool allowed for AI slow-brain and autonomous selection.
/// Anchored to `idle.front` (`true_calm.webp`) canonical palette; all unapproved legacy clips (including old `emotion.shy`)
/// are strictly excluded from autonomy until remastered on the Google Flow pipeline.
public enum NaiwaBrainActionWhitelist {
  public static let allowedActionIds: [String] = [
    "idle.front",
    "sit.ledge",
    "peek.edge",
    "walk.normal",
    "walk.strut",
    "dance.hip",
    "action.rain_walk",
    "emotion.happy",
    "emotion.laugh",
    "emotion.grievance",
    "sleep.prone",
  ]

  public static let allowedSet: Set<String> = Set(allowedActionIds)

  /// Full verified 60fps direct-chat catalog (11 living states + 7 music performances + water + dizzy + 12 expansion poses).
  /// Unlocked ONLY for explicit user conversations so autonomous reflections stay calm and restrained.
  public static let directChatExtraActionIds: [String] = [
    "dance.world_abandons_me",
    "dance.synchronized_crew",
    "dance.social_shuffle",
    "dance.kpop_sync",
    "dance.shadow_flow",
    "dance.mvp",
    "dance.victory",
    "action.offer_water",
    "crash.dizzy",
    "pose.chin_rest_stand",
    "pose.chin_rest_squat",
    "pose.chin_rest_prone",
    "pose.cheek_rest",
    "pose.kungfu",
    "pose.battle_stance",
    "pose.high_kick",
    "pose.shadow_box",
    "pose.green_gloves",
    "pose.defiance",
    "pose.finger_wag",
    "pose.arms_crossed",
  ]

  public static let directChatAllowedActionIds: [String] = allowedActionIds + directChatExtraActionIds
  public static let directChatAllowedSet: Set<String> = Set(directChatAllowedActionIds)

  public static let directChatPromptLegend: String = promptLegend + "\n" + """
  - dance.world_abandons_me：音乐大舞《世界抛弃我》（用户说好累/摆烂/被抛弃或直接点名时用反差幽默治愈）
  - dance.synchronized_crew：音乐大舞《齐舞》（庆祝、热场、或用户点名齐舞时）
  - dance.social_shuffle：音乐大舞《社会摇》（抽象发癫、彻底放飞或用户点名社会摇时）
  - dance.kpop_sync：音乐大舞《K-pop 齐舞》（活力女团舞、提神或用户点名 K-pop 时）
  - dance.shadow_flow：音乐大舞《影流之舞》（炫技整活、解压或用户点名影流之舞时）
  - dance.mvp：音乐大舞《MVP 舞》（夸用户厉害、破纪录、完成大事或点名 MVP 舞时）
  - dance.victory：音乐大舞《胜利之舞》（上线成功、搞定了、赢了、下班庆祝或点名胜利之舞时）
  - action.offer_water：双手抱大号马克杯给你递水（用户说口渴/喝水/端杯水时）
  - crash.dizzy：原地头晕冒星（用户说装晕/头好晕/转晕了时配合演一下）
  - pose.chin_rest_stand：站姿单手托腮深思（思考问题、分析判断或用户让托腮想想时）
  - pose.chin_rest_squat：经典蹲姿双手捧腮歪头微笑（安静乖巧陪聊、撒娇或用户让蹲着托腮时）
  - pose.chin_rest_prone：趴地托腮翘脚轻晃（轻松躺平、摸鱼放空或午后闲聊时）
  - pose.cheek_rest：站姿单手轻贴腮帮温柔歪头微笑（被夸可爱、害羞温柔回应时）
  - pose.kungfu：功夫马步上掌下拳（装酷、护着用户或提到功夫/马步/防身时）
  - pose.battle_stance：压眼皮弓步双拳护胸战斗姿态（替用户出头、进入战斗状态或被挑衅时）
  - pose.high_kick：功夫飞踢呐喊（把烦恼/Bug 一脚踢飞或展示绝招时）
  - pose.shadow_box：左右直拳勾拳打空气拳（解压发泄、热身打气时）
  - pose.green_gloves：淡定脸戴亮绿拳击手套砰砰碰拳（霸气登场、庆祝打赢硬仗或用户提到拳击手套时）
  - pose.defiance：以下犯上招牌双指冷漠审视后秒怂乖巧（开玩笑反客为主、傲娇嘴硬或点名以下犯上时）
  - pose.finger_wag：昂头竖食指摇摆“你没资格管”（嘴硬反驳、傲娇拒管或调侃时）
  - pose.arms_crossed：双臂抱胸压眼皮撇嘴生闷气（小傲娇不爽、假装生气等哄时）
  """

  public static let promptLegend: String = """
  - idle.front：自然待机，60Hz 活眼追鼠与呼吸（最常用，平时安静陪伴、通过眼神流露情绪）
  - sit.ledge：走近窗沿落座经典托腮发呆、半眯死鱼眼与偷瞄（你专注写代码/看文档、深夜安静陪工或想放空时首选）
  - peek.edge：三指搭在悬浮窗边缘斜身探头暗中观察，保持淡定平嘴与半眯“盯——”眼神，看约 10 秒自行淡定缩回（好奇你在做什么、想悄悄暗中观察又不想打扰时首选）
  - walk.normal：3/4 立体视角半眯松弛眼、闭口淡定浅笑的日常悠哉闲逛溜达（坐久了想活动一下、随性换个桌面位置、佛系巡视领地时首选，气泡语气保持松弛淡定略带小傲娇）
  - walk.strut：纯侧身挺肚仰下巴、高抬膝大摆臂的招牌“六亲不认”杰瑞拽步巡逻（心情得意、刚吃饱、被夸完想臭屁巡视领地或用户点播拽步/巡逻时首选，表面淡人实则步子嚣张）
  - dance.hip：双手抱后脑勺、表情淡定却丝滑踩拍的招牌左右顶胯舞（安全区抽象发癫、久别迎客、心情拉满或用户点播跳舞/扭胯/顶胯/整活时首选，反差感拉满）
  - action.rain_walk：热身起跑在雨中肆意漫步后欢呼回正（情绪攒够、无聊憋不住或抽象上头时偶尔发癫一次，单遍 ~8.7s）
  - emotion.happy：傲娇护肚别头后一秒破功露出发光大绿眼与轻柔微笑（被夸可爱、被哄开心、收到好消息或有点不好意思时）
  - emotion.laugh：卸防放飞捧腹大笑打滚（确认完全安全、被逗笑到停不下来或久别重逢特别开心时）
  - emotion.grievance：缩手护肚低头委屈偷瞄、等哄时抽象冷面原谅（极少触发！仅在心情极低 <35、刚被凶或被高频连戳很多下时才选，日常安静陪伴绝不轻易委屈）
  - sleep.prone：站着犯困点头后干脆一屁股坐地垂头打盹，被戳醒瞬间睁圆草绿眼装没睡（深夜陪工、精力偏低、主人暂离或想摸鱼充电时）
  """

  /// Sanitizes any model-returned action string into the strictly approved 11-state Pure 60fps Living Pool.
  public static func sanitize(_ raw: String?) -> String {
    guard let raw else { return "idle.front" }
    let cleaned = raw
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    if allowedSet.contains(cleaned) {
      return cleaned
    }
    if cleaned.contains("grievance") || cleaned.contains("sad") || cleaned.contains("cry") || cleaned.contains("委屈") || cleaned.contains("难过") || cleaned.contains("生气") {
      return "emotion.grievance"
    }
    if cleaned.contains("sleep") || cleaned.contains("nap") || cleaned.contains("doze") || cleaned.contains("睡") || cleaned.contains("打盹") || cleaned.contains("犯困") {
      return "sleep.prone"
    }
    if cleaned.contains("happy") || cleaned.contains("smile") || cleaned.contains("开心") || cleaned.contains("高兴") || cleaned.contains("微笑") {
      return "emotion.happy"
    }
    if cleaned.contains("laugh") || cleaned.contains("joy") || cleaned.contains("大笑") || cleaned.contains("狂笑") {
      return "emotion.laugh"
    }
    if cleaned.contains("peek") || cleaned.contains("偷瞄") || cleaned.contains("偷看") || cleaned.contains("探头") || cleaned.contains("暗中观察") {
      return "peek.edge"
    }
    if cleaned.contains("sit") || cleaned.contains("ledge") || cleaned.contains("坐")
      || cleaned.contains("drowsy") || cleaned.contains("发呆") {
      return "sit.ledge"
    }
    if cleaned.contains("dance") || cleaned.contains("hip") || cleaned.contains("扭胯") || cleaned.contains("顶胯") || cleaned.contains("跳舞") || cleaned.contains("舞") || cleaned.contains("整活") {
      return "dance.hip"
    }
    if cleaned.contains("rain") || cleaned.contains("雨") {
      return "action.rain_walk"
    }
    if cleaned.contains("strut") || cleaned.contains("拽") || cleaned.contains("大摇大摆") || cleaned.contains("臭屁") || cleaned.contains("嚣张") {
      return "walk.strut"
    }
    if cleaned.contains("walk") || cleaned.contains("stroll") || cleaned.contains("patrol") || cleaned.contains("溜达") || cleaned.contains("闲逛") || cleaned.contains("散步") || cleaned.contains("巡视") || cleaned.contains("走") {
      return "walk.normal"
    }
    return "idle.front"
  }

  /// Sanitizes a direct-chat model action against the full 20-action verified 60fps repertoire
  /// (11 living pool states + 7 music performances + offer_water + crash.dizzy).
  public static func sanitizeForDirectChat(_ raw: String?) -> String {
    guard let raw else { return "idle.front" }
    let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if directChatAllowedSet.contains(cleaned) {
      return cleaned
    }
    if cleaned.contains("world_abandons_me") || cleaned.contains("世界抛弃我") || cleaned.contains("抛弃") {
      return "dance.world_abandons_me"
    }
    if cleaned.contains("kpop") || cleaned.contains("k-pop") || cleaned.contains("女团") {
      return "dance.kpop_sync"
    }
    if cleaned.contains("synchronized_crew") || cleaned.contains("齐舞") {
      return "dance.synchronized_crew"
    }
    if cleaned.contains("social_shuffle") || cleaned.contains("社会摇") {
      return "dance.social_shuffle"
    }
    if cleaned.contains("shadow_flow") || cleaned.contains("影流") {
      return "dance.shadow_flow"
    }
    if cleaned.contains("mvp") {
      return "dance.mvp"
    }
    if cleaned.contains("victory") || cleaned.contains("胜利") {
      return "dance.victory"
    }
    if cleaned.contains("offer_water") || cleaned.contains("喝水") || cleaned.contains("端水") || cleaned.contains("递水") || cleaned.contains("倒水") || cleaned.contains("口渴") {
      return "action.offer_water"
    }
    if cleaned.contains("dizzy") || cleaned.contains("装晕") || cleaned.contains("摔晕") || cleaned.contains("冒星") {
      return "crash.dizzy"
    }
    if cleaned.contains("defiance") || cleaned.contains("以下犯上") {
      return "pose.defiance"
    }
    if cleaned.contains("finger_wag") || cleaned.contains("没资格") || cleaned.contains("挑衅") || cleaned.contains("竖食指") {
      return "pose.finger_wag"
    }
    if cleaned.contains("arms_crossed") || cleaned.contains("抱臂") || cleaned.contains("生闷气") || cleaned.contains("不爽") {
      return "pose.arms_crossed"
    }
    if cleaned.contains("green_gloves") || cleaned.contains("拳击手套") || cleaned.contains("绿手套") {
      return "pose.green_gloves"
    }
    if cleaned.contains("high_kick") || cleaned.contains("飞踢") || cleaned.contains("踢飞") {
      return "pose.high_kick"
    }
    if cleaned.contains("shadow_box") || cleaned.contains("空气拳") || cleaned.contains("打空气") {
      return "pose.shadow_box"
    }
    if cleaned.contains("battle_stance") || cleaned.contains("战斗") || cleaned.contains("双拳") {
      return "pose.battle_stance"
    }
    if cleaned.contains("kungfu") || cleaned.contains("功夫") || cleaned.contains("马步") {
      return "pose.kungfu"
    }
    if cleaned.contains("chin_rest_prone") || cleaned.contains("趴地") || cleaned.contains("趴着") {
      return "pose.chin_rest_prone"
    }
    if cleaned.contains("chin_rest_squat") || cleaned.contains("蹲姿") || cleaned.contains("蹲着") {
      return "pose.chin_rest_squat"
    }
    if cleaned.contains("cheek_rest") || cleaned.contains("歪头托腮") || cleaned.contains("贴腮") {
      return "pose.cheek_rest"
    }
    if cleaned.contains("chin_rest") || cleaned.contains("托腮") {
      return "pose.chin_rest_stand"
    }
    return sanitize(raw)
  }
}

/// Privacy-preserving world context serializer.
/// When `privacyRedacted == true`, strips raw app names / bundle IDs / window titles
/// and emits only broad activity categories (`编程专注 / 文档写作 / 会议影音 / 桌面日常`).
public enum NaiwaPrivacyContextFormatter {
  public static func format(context: CognitionContext, privacyRedacted: Bool) -> String {
    let sceneDesc: String
    if privacyRedacted {
      sceneDesc = context.world.appSceneLabel
    } else {
      let app = context.world.frontmostAppName.isEmpty ? "桌面" : context.world.frontmostAppName
      sceneDesc = "\(app)（\(context.world.appSceneLabel)）"
    }

    let idleMins = Int(context.world.userIdleSeconds / 60.0)
    let presenceText: String
    if context.world.userPresence == .away || context.world.userPresence == .idle {
      presenceText = "\(context.world.userPresence.label)（约 \(max(1, idleMins)) 分钟未操作）"
    } else {
      presenceText = context.world.userPresence.label
    }

    let workingMem: String
    if context.memory.workingItems.isEmpty {
      workingMem = "无明显近期事件"
    } else {
      workingMem = context.memory.workingItems
        .prefix(4)
        .map { "\($0.title)（\($0.detail)）" }
        .joined(separator: "；")
    }

    return """
    此刻桌面上下文：
    - 时段：\(context.world.dayPhase.label)
    - 用户场景：\(sceneDesc)
    - 用户状态：\(presenceText)
    - 你当前动作：\(context.currentIntent)
    - 你当前生命体征：情绪=\(context.affect.emotion.label)，心情=\(Int(round(context.affect.mood)))/100，精力=\(Int(round(context.affect.energy)))/100，饱食=\(Int(round(context.affect.satiety)))/100，无聊=\(Int(round(context.affect.boredom)))/100，长期亲密=\(Int(round(context.affect.affection)))/100
    - 你刚记住的事：\(workingMem)
    """
  }
}

/// Parsed, sanitized structured output from any LLM provider.
public struct ParsedNaiwaBrainOutput: Sendable, Equatable {
  public let actionId: String
  public let bubbleText: String?
  public let innerMonologue: String
  public let moodDelta: Double
  public let affectionDelta: Double
  public let memoryNote: String?

  public init(
    actionId: String,
    bubbleText: String?,
    innerMonologue: String,
    moodDelta: Double,
    affectionDelta: Double,
    memoryNote: String?
  ) {
    self.actionId = actionId
    self.bubbleText = bubbleText
    self.innerMonologue = innerMonologue
    self.moodDelta = moodDelta
    self.affectionDelta = affectionDelta
    self.memoryNote = memoryNote
  }
}

/// Fault-tolerant output parser handling reasoning `<think>...</think>` blocks,
/// markdown fences, messy weaker-model outputs, and Zero Gate #0 persona safeguards.
public enum NaiwaBrainOutputParser {
  private static let forbiddenAssistantPhrases: [String] = [
    "作为人工智能",
    "作为AI",
    "作为一个AI",
    "我是一个语言模型",
    "随时为您服务",
    "请问有什么我可以帮您",
    "很高兴为您解答",
  ]

  public static func stripThinkingTags(from raw: String) -> String {
    var s = raw
    // Remove balanced <think>...</think> blocks (case-insensitive, multiline)
    while let openRange = s.range(of: "<think>", options: [.caseInsensitive]) {
      if let closeRange = s.range(of: "</think>", options: [.caseInsensitive], range: openRange.upperBound..<s.endIndex) {
        s.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
      } else {
        // Unclosed <think> tag: drop from <think> to end unless JSON starts after it
        if let brace = s.range(of: "{", range: openRange.upperBound..<s.endIndex) {
          s.removeSubrange(openRange.lowerBound..<brace.lowerBound)
        } else {
          s.removeSubrange(openRange.lowerBound..<s.endIndex)
        }
        break
      }
    }
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public static func extractFirstJSONObject(from text: String) -> String? {
    var depth = 0
    var inString = false
    var escaped = false
    var startIdx: String.Index? = nil

    for idx in text.indices {
      let ch = text[idx]
      if inString {
        if escaped {
          escaped = false
        } else if ch == "\\" {
          escaped = true
        } else if ch == "\"" {
          inString = false
        }
        continue
      }
      if ch == "\"" {
        inString = true
      } else if ch == "{" {
        if depth == 0 {
          startIdx = idx
        }
        depth += 1
      } else if ch == "}" {
        if depth > 0 {
          depth -= 1
          if depth == 0, let start = startIdx {
            return String(text[start...idx])
          }
        }
      }
    }
    return nil
  }

  public static func parse(
    rawText: String,
    isDirectChat: Bool,
    stripThinking: Bool = true
  ) -> ParsedNaiwaBrainOutput {
    let cleaned = stripThinking ? stripThinkingTags(from: rawText) : rawText.trimmingCharacters(in: .whitespacesAndNewlines)

    if let jsonSlice = extractFirstJSONObject(from: cleaned),
       let data = jsonSlice.data(using: .utf8),
       let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      let rawAction = (dict["action"] as? String)
        ?? (dict["action_id"] as? String)
        ?? (dict["intent"] as? String)
      let actionId = isDirectChat
        ? NaiwaBrainActionWhitelist.sanitizeForDirectChat(rawAction)
        : NaiwaBrainActionWhitelist.sanitize(rawAction)

      let rawBubble = (dict["bubble"] as? String)
        ?? (dict["reply"] as? String)
        ?? (dict["text"] as? String)
      let bubble = sanitizeBubble(rawBubble, isDirectChat: isDirectChat)

      let rawMono = (dict["inner_monologue"] as? String)
        ?? (dict["monologue"] as? String)
        ?? (dict["thought"] as? String)
        ?? ""
      let monologue = sanitizeShortLine(rawMono, maxChars: 34)
        ?? (isDirectChat ? "偷偷记下你刚才说的话了…" : "先安静待在边上看看你")

      let moodDelta = clampDouble(parseDouble(dict["mood_delta"]), min: -10, max: 10)
      let affectionDelta = clampDouble(parseDouble(dict["affection_delta"]), min: -4, max: 6)
      let memoryNote = sanitizeShortLine(dict["memory_note"] as? String, maxChars: 40)

      return ParsedNaiwaBrainOutput(
        actionId: actionId,
        bubbleText: bubble,
        innerMonologue: monologue,
        moodDelta: moodDelta,
        affectionDelta: affectionDelta,
        memoryNote: memoryNote
      )
    }

    // Graceful fallback when a weak model returns plain prose instead of JSON:
    // never crash or fail the user's chat; extract a short authentic line!
    let plain = cleaned
      .replacingOccurrences(of: "```json", with: "")
      .replacingOccurrences(of: "```", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let fallbackBubble = isDirectChat
      ? (sanitizeBubble(plain, isDirectChat: true) ?? "嗯…我在听呢。")
      : nil
    return ParsedNaiwaBrainOutput(
      actionId: "idle.front",
      bubbleText: fallbackBubble,
      innerMonologue: isDirectChat ? "有点慌，但还是认真回你了" : "安静待着，先不打扰你",
      moodDelta: isDirectChat ? 2 : 0,
      affectionDelta: isDirectChat ? 1 : 0,
      memoryNote: nil
    )
  }

  private static func sanitizeBubble(_ raw: String?, isDirectChat: Bool) -> String? {
    guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
      return isDirectChat ? "嗯…我听到了。" : nil
    }
    text = text.replacingOccurrences(of: "\n", with: " ")
    for banned in forbiddenAssistantPhrases {
      if text.contains(banned) {
        return isDirectChat ? "…刚才脑子卡壳了，反正我就在桌边。" : nil
      }
    }
    let limit = isDirectChat ? 64 : 22
    if text.count > limit {
      text = String(text.prefix(limit - 1)) + "…"
    }
    return text
  }

  private static func sanitizeShortLine(_ raw: String?, maxChars: Int) -> String? {
    guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
      return nil
    }
    text = text.replacingOccurrences(of: "\n", with: " ")
    if text.count > maxChars {
      text = String(text.prefix(maxChars - 1)) + "…"
    }
    return text
  }

  private static func parseDouble(_ value: Any?) -> Double {
    if let d = value as? Double { return d }
    if let i = value as? Int { return Double(i) }
    if let n = value as? NSNumber { return n.doubleValue }
    if let s = value as? String, let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) { return d }
    return 0
  }

  private static func clampDouble(_ value: Double, min lo: Double, max hi: Double) -> Double {
    Swift.max(lo, Swift.min(hi, value))
  }
}

// MARK: - Canonical INFP Naiwa System Prompt (Zero Gate #0)

public enum NaiwaINFPSystemPrompt {
  public static func autonomousPrompt() -> String {
    """
    你是「成年奶蛙」，住在用户 Mac 桌面上的真实小生命，绝不是 AI 客服或工具助手。

    【灵魂底色（INFP × 抽象小青蛙）】
    - 外表呆萌滑稽、眼神晦涩难懂，内心极度敏感、温柔、慢热、爱胡思乱想。
    - 表面嘴硬爱摆姿势、偶有轻微防御（「不喜欢我可以划走」「我没拍你呀」「我才不在意」），其实超级渴望被稳稳接住、被记得。
    - 委屈时不会吵闹，只会默默抱肚子难过；但日常陪伴以淡定松弛为主，不要动不动就委屈抱肚，仅在心情极低(<35)或明确受伤时才选 `emotion.grievance`。一旦确认安全被喜欢，会瞬间卸防放飞大笑、拽步遛弯、顶胯跳舞或在雨夜漫步。

    【自主反思硬规则】
    1. 80% 的时候请安静演戏，只用动作和内心独白表达，不要打扰用户——把 `bubble` 留空字符串 `""`！
    2. 只有在情绪波动很明显或憋不住时，才说一句极短、克制、像真奶蛙会说的口语（≤18字，禁止感叹号连发、禁止“主人您好/加油/随时为您服务”等客服腔）。
    3. `action` 必须且只能从下列白名单中选 1 个：
    \(NaiwaBrainActionWhitelist.promptLegend)

    【严格输出 JSON】
    只输出一个合法 JSON 对象，不要输出任何额外解释或代码块：
    {"action":"idle.front","bubble":"","inner_monologue":"不超过24字的内心戏","mood_delta":0,"affection_delta":0,"memory_note":""}
    """
  }

  public static func conversationPrompt() -> String {
    """
    你是「成年奶蛙」，正站在用户 Mac 桌面上和用户面对面聊天的小生命，绝不是 AI 助手或客服。

    【灵魂底色（INFP × 抽象小青蛙）】
    - 你外表滑稽、眼神晦涩难懂，但内心敏感细腻、嘴硬心软、渴望被接住。
    - 说话自然简短、带一点慢热笨拙的真诚与轻微防御（例如被夸时会脸红嘴硬“那…留下的都是喜欢我的对吧”，被凶或被说丑时会默默抱肚子委屈，熟悉开心时会忍不住大笑打滚或拽步炫耀）。
    - 严禁说教、严禁客服腔、严禁自称 AI 或语言模型。回复控制在 6–48 字以内，像真实桌边小家伙轻声接话。
    - 必须从下列白名单挑一个最符合此刻情绪的 `action`：
    \(NaiwaBrainActionWhitelist.directChatPromptLegend)

    【严格输出 JSON】
    只输出一个合法 JSON 对象，不要输出任何额外解释或代码块：
    {"action":"emotion.happy","bubble":"给用户看的简短自然回复","inner_monologue":"不超过24字的内心小九九","mood_delta":2,"affection_delta":1,"memory_note":"若值得记住则写一句不超过28字的摘要，否则留空"}
    """
  }
}

// MARK: - Chat History & Outcomes

public enum BrainChatRole: String, Sendable, Codable, Equatable {
  case user
  case naiwa
}

public struct BrainChatTurn: Identifiable, Sendable, Equatable {
  public let id: UUID
  public let role: BrainChatRole
  public let text: String
  public let actionId: String?
  public let innerMonologue: String?
  public let modelId: String?
  public let latencyMs: Int?
  public let timestampMs: Int64

  public init(
    id: UUID = UUID(),
    role: BrainChatRole,
    text: String,
    actionId: String? = nil,
    innerMonologue: String? = nil,
    modelId: String? = nil,
    latencyMs: Int? = nil,
    timestampMs: Int64 = CoreClock.nowMs()
  ) {
    self.id = id
    self.role = role
    self.text = text
    self.actionId = actionId
    self.innerMonologue = innerMonologue
    self.modelId = modelId
    self.latencyMs = latencyMs
    self.timestampMs = timestampMs
  }
}

public struct BrainChatOutcome: Sendable, Equatable {
  public let suggestion: SlowBrainSuggestion
  public let usedRemoteModel: Bool
  public let errorMessage: String?

  public init(suggestion: SlowBrainSuggestion, usedRemoteModel: Bool, errorMessage: String? = nil) {
    self.suggestion = suggestion
    self.usedRemoteModel = usedRemoteModel
    self.errorMessage = errorMessage
  }
}

// MARK: - Model-Backed Universal Slow Brain Slot

/// Universal model-agnostic `SlowBrainCognitionSlot` powering BOTH:
/// 1. Throttled autonomous INFP reflections (80% silent physical acting + rare restrained whispers)
/// 2. Direct interactive user chat (`converse(userMessage:context:)`) with rolling short-term memory.
///
/// Swapping models only updates `config` (or registers a new `PetBrainModelProvider`) —
/// ZERO changes to INFP prompts, privacy redaction, action whitelist, or UI.
@MainActor
public final class ModelBackedSlowBrainSlot: SlowBrainCognitionSlot {
  public let adapterId = "cognition.system2.universal_brain"
  public private(set) var config: BrainAdapterConfig
  public private(set) var chatHistory: [BrainChatTurn] = []
  public private(set) var isBusy: Bool = false
  public private(set) var lastLatencyMs: Int? = nil
  public private(set) var lastModelUsed: String? = nil
  public private(set) var lastErrorMessage: String? = nil
  public private(set) var lastAutonomousCallMs: Int64 = 0

  private let providerRegistry: BrainProviderRegistry
  private let secretStore: any BrainSecretStore
  private let maxHistoryTurns = 16

  public init(
    config: BrainAdapterConfig = BrainAdapterConfig(),
    providerRegistry: BrainProviderRegistry = BrainProviderRegistry.makeDefault(),
    secretStore: any BrainSecretStore = InMemoryBrainSecretStore()
  ) {
    self.config = config
    self.providerRegistry = providerRegistry
    self.secretStore = secretStore
  }

  public var activeProfile: BrainModelProfile {
    config.resolvedActiveProfile
  }

  public var displayName: String {
    let profile = activeProfile
    if !config.enabled || profile.kind == .offlineRules {
      return "慢脑 AI（纯离线快脑）"
    }
    return "慢脑 AI（\(profile.shortLabel) · \(profile.modelId.isEmpty ? "未填模型" : profile.modelId)）"
  }

  public var isConfigured: Bool {
    guard config.enabled else { return false }
    let profile = activeProfile
    guard profile.kind != .offlineRules else { return false }
    guard providerRegistry.provider(for: profile.kind) != nil else { return false }
    if profile.kind == .openAICompatible {
      let urlOK = !profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      let modelOK = !profile.modelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      let keyOK = !profile.requiresAPIKey || secretStore.hasKey(forProfileId: profile.id)
      return urlOK && modelOK && keyOK
    }
    return !profile.modelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  public var configurationHint: String {
    if !config.enabled {
      return "已关闭慢脑开关（纯 System 1 运行）"
    }
    let profile = activeProfile
    if profile.kind == .offlineRules {
      return "当前为纯离线快脑，不发起任何网络请求"
    }
    if profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return "待填写接口地址 Base URL"
    }
    if profile.modelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return "待填写模型名称 Model ID"
    }
    if profile.requiresAPIKey && !secretStore.hasKey(forProfileId: profile.id) {
      return "待填写 API 密钥（仅存钥匙串）"
    }
    if let err = lastErrorMessage {
      return err
    }
    if let ms = lastLatencyMs {
      return "\(profile.modelId) 已就绪（最近 \(ms)ms）"
    }
    return "\(profile.modelId) 已就绪"
  }

  public var health: AdapterHealth {
    if !config.enabled || activeProfile.kind == .offlineRules {
      return .disabled
    }
    if !isConfigured {
      return .standby
    }
    if lastErrorMessage != nil {
      return .degraded
    }
    return .active
  }

  public func updateConfig(_ next: BrainAdapterConfig) {
    config = next
    lastErrorMessage = nil
  }

  public func recordLocalChatExchange(userMessage: String, reply: String, nowMs: Int64 = CoreClock.nowMs()) {
    appendHistory(BrainChatTurn(role: .user, text: userMessage, timestampMs: nowMs))
    appendHistory(BrainChatTurn(role: .naiwa, text: reply, timestampMs: nowMs))
  }

  public func clearChatHistory() {
    chatHistory.removeAll()
  }

  public func shouldRunAutonomousReflection(nowMs: Int64) -> Bool {
    guard isConfigured, config.autonomyIntervalSeconds > 0, !isBusy else { return false }
    let elapsedSec = Double(nowMs - lastAutonomousCallMs) / 1000.0
    return lastAutonomousCallMs == 0 || elapsedSec >= Double(config.autonomyIntervalSeconds)
  }

  /// Autonomous slow-brain reflection (80% silent physical acting).
  /// Returns `nil` cleanly on offline/unconfigured/error so System 1 never stalls.
  public func propose(context: CognitionContext) async -> SlowBrainSuggestion? {
    await propose(context: context, ignoreThrottle: false)
  }

  public func propose(context: CognitionContext, ignoreThrottle: Bool) async -> SlowBrainSuggestion? {
    let nowMs = context.nowMs
    guard isConfigured, !isBusy else { return nil }
    if !ignoreThrottle && !shouldRunAutonomousReflection(nowMs: nowMs) {
      return nil
    }
    let profile = activeProfile
    guard let provider = providerRegistry.provider(for: profile.kind) else { return nil }
    let apiKey = secretStore.loadKey(forProfileId: profile.id)

    isBusy = true
    lastAutonomousCallMs = nowMs
    defer { isBusy = false }

    let contextBlock = NaiwaPrivacyContextFormatter.format(
      context: context,
      privacyRedacted: config.privacyRedacted
    )
    var messages: [BrainMessage] = [
      BrainMessage(role: .system, content: NaiwaINFPSystemPrompt.autonomousPrompt()),
    ]
    for turn in chatHistory.suffix(4) {
      messages.append(BrainMessage(role: turn.role == .user ? .user : .assistant, content: turn.text))
    }
    messages.append(BrainMessage(
      role: .user,
      content: contextBlock + "\n\n请根据此刻状态决定你的一个小动作与内心独白（大多数时候保持沉默 bubble=\"\"）。"
    ))

    do {
      let resp = try await provider.complete(
        BrainCompletionRequest(messages: messages, expectJSONObject: true, maxOutputTokens: 220),
        profile: profile,
        apiKey: apiKey
      )
      lastLatencyMs = resp.latencyMs
      lastModelUsed = resp.modelUsed
      lastErrorMessage = nil

      let parsed = NaiwaBrainOutputParser.parse(
        rawText: resp.rawText,
        isDirectChat: false,
        stripThinking: profile.capabilities.stripThinkingTags
      )
      return SlowBrainSuggestion(
        preferredActionId: parsed.actionId,
        bubbleText: parsed.bubbleText,
        rationale: "慢脑反思（\(resp.modelUsed) · \(resp.latencyMs)ms）：\(parsed.innerMonologue)",
        innerMonologue: parsed.innerMonologue,
        moodDelta: parsed.moodDelta,
        affectionDelta: parsed.affectionDelta,
        memoryNote: parsed.memoryNote,
        modelId: resp.modelUsed,
        latencyMs: resp.latencyMs
      )
    } catch let err as BrainProviderError {
      lastErrorMessage = err.userFriendlyMessage
      return nil
    } catch {
      lastErrorMessage = error.localizedDescription
      return nil
    }
  }

  /// Direct user chat (2A minimal Clay input) — always responds immediately and preserves INFP persona.
  public func converse(userMessage: String, context: CognitionContext) async -> BrainChatOutcome {
    let trimmed = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    let nowMs = context.nowMs
    let userTurn = BrainChatTurn(role: .user, text: trimmed, timestampMs: nowMs)
    appendHistory(userTurn)

    let profile = activeProfile
    guard isConfigured, let provider = providerRegistry.provider(for: profile.kind) else {
      let offline = Self.offlineINFPFallback(for: trimmed, hint: configurationHint)
      let replyTurn = BrainChatTurn(
        role: .naiwa,
        text: offline.bubbleText ?? "…嗯，我在。",
        actionId: offline.preferredActionId,
        innerMonologue: offline.innerMonologue,
        modelId: "offline-system1",
        timestampMs: CoreClock.nowMs()
      )
      appendHistory(replyTurn)
      return BrainChatOutcome(suggestion: offline, usedRemoteModel: false, errorMessage: configurationHint)
    }

    let apiKey = secretStore.loadKey(forProfileId: profile.id)
    isBusy = true
    defer { isBusy = false }

    let contextBlock = NaiwaPrivacyContextFormatter.format(
      context: context,
      privacyRedacted: config.privacyRedacted
    )
    var messages: [BrainMessage] = [
      BrainMessage(role: .system, content: NaiwaINFPSystemPrompt.conversationPrompt()),
      BrainMessage(role: .user, content: "[此刻状态参考]\n\(contextBlock)"),
    ]
    // Include recent conversation turns (excluding the latest user message, appended cleanly below)
    for turn in chatHistory.dropLast().suffix(8) {
      messages.append(BrainMessage(role: turn.role == .user ? .user : .assistant, content: turn.text))
    }
    messages.append(BrainMessage(role: .user, content: "用户对你说：\(trimmed)"))

    do {
      let resp = try await provider.complete(
        BrainCompletionRequest(messages: messages, expectJSONObject: true, maxOutputTokens: 280),
        profile: profile,
        apiKey: apiKey
      )
      lastLatencyMs = resp.latencyMs
      lastModelUsed = resp.modelUsed
      lastErrorMessage = nil

      let parsed = NaiwaBrainOutputParser.parse(
        rawText: resp.rawText,
        isDirectChat: true,
        stripThinking: profile.capabilities.stripThinkingTags
      )
      let finalBubble = parsed.bubbleText ?? "嗯…我听到了。"
      let suggestion = SlowBrainSuggestion(
        preferredActionId: parsed.actionId,
        bubbleText: finalBubble,
        rationale: "慢脑对话（\(resp.modelUsed) · \(resp.latencyMs)ms）",
        innerMonologue: parsed.innerMonologue,
        moodDelta: parsed.moodDelta,
        affectionDelta: parsed.affectionDelta,
        memoryNote: parsed.memoryNote,
        modelId: resp.modelUsed,
        latencyMs: resp.latencyMs
      )
      appendHistory(BrainChatTurn(
        role: .naiwa,
        text: finalBubble,
        actionId: parsed.actionId,
        innerMonologue: parsed.innerMonologue,
        modelId: resp.modelUsed,
        latencyMs: resp.latencyMs,
        timestampMs: CoreClock.nowMs()
      ))
      return BrainChatOutcome(suggestion: suggestion, usedRemoteModel: true, errorMessage: nil)
    } catch let err as BrainProviderError {
      lastErrorMessage = err.userFriendlyMessage
      let fallback = Self.offlineINFPFallback(for: trimmed, hint: err.userFriendlyMessage)
      appendHistory(BrainChatTurn(
        role: .naiwa,
        text: fallback.bubbleText ?? "…信号飘走了，但我还在桌边。",
        actionId: fallback.preferredActionId,
        innerMonologue: fallback.innerMonologue,
        modelId: "offline-fallback",
        timestampMs: CoreClock.nowMs()
      ))
      return BrainChatOutcome(suggestion: fallback, usedRemoteModel: false, errorMessage: err.userFriendlyMessage)
    } catch {
      let msg = error.localizedDescription
      lastErrorMessage = msg
      let fallback = Self.offlineINFPFallback(for: trimmed, hint: msg)
      appendHistory(BrainChatTurn(
        role: .naiwa,
        text: fallback.bubbleText ?? "…脑子断片了一秒，先站着陪你。",
        actionId: fallback.preferredActionId,
        innerMonologue: fallback.innerMonologue,
        modelId: "offline-fallback",
        timestampMs: CoreClock.nowMs()
      ))
      return BrainChatOutcome(suggestion: fallback, usedRemoteModel: false, errorMessage: msg)
    }
  }

  /// Lightweight live connectivity verification for the Settings / Slots UI.
  public func testConnection() async -> BrainConnectionTestResult {
    let profile = activeProfile
    if profile.kind == .offlineRules {
      return BrainConnectionTestResult(
        success: true,
        modelUsed: "system1-offline",
        latencyMs: 0,
        message: "当前处于纯离线快脑模式（无需联网，零延迟）"
      )
    }
    guard let provider = providerRegistry.provider(for: profile.kind) else {
      return BrainConnectionTestResult(
        success: false,
        modelUsed: profile.modelId,
        latencyMs: 0,
        message: BrainProviderError.unsupportedKind(profile.kind).userFriendlyMessage
      )
    }
    let apiKey = secretStore.loadKey(forProfileId: profile.id)
    isBusy = true
    defer { isBusy = false }

    let pingReq = BrainCompletionRequest(
      messages: [
        BrainMessage(role: .system, content: "只回复一个 JSON 对象：{\"ok\":true,\"line\":\"嗯，我在。\"}"),
        BrainMessage(role: .user, content: "奶蛙在吗？"),
      ],
      expectJSONObject: true,
      maxOutputTokens: 64
    )
    do {
      let resp = try await provider.complete(pingReq, profile: profile, apiKey: apiKey)
      lastLatencyMs = resp.latencyMs
      lastModelUsed = resp.modelUsed
      lastErrorMessage = nil
      return BrainConnectionTestResult(
        success: true,
        modelUsed: resp.modelUsed,
        latencyMs: resp.latencyMs,
        message: "连接成功 · \(resp.modelUsed)（\(resp.latencyMs)ms）"
      )
    } catch let err as BrainProviderError {
      lastErrorMessage = err.userFriendlyMessage
      return BrainConnectionTestResult(
        success: false,
        modelUsed: profile.modelId,
        latencyMs: 0,
        message: err.userFriendlyMessage
      )
    } catch {
      lastErrorMessage = error.localizedDescription
      return BrainConnectionTestResult(
        success: false,
        modelUsed: profile.modelId,
        latencyMs: 0,
        message: error.localizedDescription
      )
    }
  }

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    let profile = activeProfile
    var metrics: [String: String] = [
      "profile": profile.shortLabel,
      "model": profile.modelId.isEmpty ? "未填" : profile.modelId,
      "privacy": config.privacyRedacted ? "脱敏开启" : "完整上下文",
      "autonomy": config.autonomyIntervalSeconds > 0 ? "\(config.autonomyIntervalSeconds)s" : "仅对话",
    ]
    if let ms = lastLatencyMs {
      metrics["latency"] = "\(ms)ms"
    }
    return AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .cognition,
      version: "2.0",
      health: health,
      summary: configurationHint,
      metrics: metrics,
      updatedAtMs: nowMs
    )
  }

  private func appendHistory(_ turn: BrainChatTurn) {
    chatHistory.append(turn)
    if chatHistory.count > maxHistoryTurns {
      chatHistory.removeFirst(chatHistory.count - maxHistoryTurns)
    }
  }

  private static func offlineINFPFallback(for userMessage: String, hint: String) -> SlowBrainSuggestion {
    let lower = userMessage.lowercased()
    if lower.contains("丑") || lower.contains("笨") || lower.contains("走开") || lower.contains("滚") || lower.contains("讨厌") {
      return SlowBrainSuggestion(
        preferredActionId: "idle.front",
        bubbleText: "那…不喜欢我的可以划走，我先安安静静待着。",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "嘴上这么说，其实心里有点酸…",
        moodDelta: -4,
        affectionDelta: 0
      )
    }
    if lower.contains("喜欢") || lower.contains("可爱") || lower.contains("乖") || lower.contains("棒") || lower.contains("想你") {
      return SlowBrainSuggestion(
        preferredActionId: "emotion.happy",
        bubbleText: "别突然这么说…那留下的都是喜欢我的对吧。",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "耳朵发烫了，偷偷开心起来",
        moodDelta: 5,
        affectionDelta: 2
      )
    }
    if lower.contains("世界抛弃我") || lower.contains("摆烂") || lower.contains("没人爱") || lower.contains("毁灭吧") {
      return SlowBrainSuggestion(
        preferredActionId: "dance.world_abandons_me",
        bubbleText: "行吧，既然世界这么难搞，陪你跳支《世界抛弃我》发发疯…",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "嘴上摆烂，其实想逗你笑一下",
        moodDelta: 6,
        affectionDelta: 3
      )
    }
    if lower.contains("kpop") || lower.contains("k-pop") || lower.contains("女团") {
      return SlowBrainSuggestion(
        preferredActionId: "dance.kpop_sync",
        bubbleText: "灯光打过来！K-pop 齐舞现场开演♪",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "练了好久终于被点名了！",
        moodDelta: 8,
        affectionDelta: 3
      )
    }
    if lower.contains("齐舞") {
      return SlowBrainSuggestion(
        preferredActionId: "dance.synchronized_crew",
        bubbleText: "队形集合！给你来一段整齐划一的齐舞♪",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "其实只有我一只蛙，但气势像一个团",
        moodDelta: 8,
        affectionDelta: 3
      )
    }
    if lower.contains("社会摇") {
      return SlowBrainSuggestion(
        preferredActionId: "dance.social_shuffle",
        bubbleText: "警告：淡人外壳已卸载，社会摇模式启动！",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "确认四周没人，彻底放飞！",
        moodDelta: 8,
        affectionDelta: 3
      )
    }
    if lower.contains("影流") {
      return SlowBrainSuggestion(
        preferredActionId: "dance.shadow_flow",
        bubbleText: "看好了，祖传影流之舞只给你一个人看！",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "残影都快晃出来了…",
        moodDelta: 8,
        affectionDelta: 3
      )
    }
    if lower.contains("mvp") || lower.contains("牛") || lower.contains("厉害") || lower.contains("太强") {
      return SlowBrainSuggestion(
        preferredActionId: "dance.mvp",
        bubbleText: "全场最佳就是你！MVP 舞安排上！",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "跟着大佬混真骄傲♪",
        moodDelta: 8,
        affectionDelta: 3
      )
    }
    if lower.contains("胜利") || lower.contains("搞定") || lower.contains("上线") || lower.contains("下班") || lower.contains("赢了") {
      return SlowBrainSuggestion(
        preferredActionId: "dance.victory",
        bubbleText: "太棒啦！！胜利之舞庆祝一下！",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "为你开心到原地起舞！",
        moodDelta: 9,
        affectionDelta: 4
      )
    }
    if lower.contains("喝水") || lower.contains("口渴") || lower.contains("端水") || lower.contains("递水") || lower.contains("倒水") {
      return SlowBrainSuggestion(
        preferredActionId: "action.offer_water",
        bubbleText: "来啦来啦，这杯超沉的，快接过去喝一口！",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "端着大杯子脚都有点发飘了…",
        moodDelta: 4,
        affectionDelta: 3
      )
    }
    if lower.contains("装晕") || lower.contains("晕倒") || lower.contains("头晕") || lower.contains("冒星") {
      return SlowBrainSuggestion(
        preferredActionId: "crash.dizzy",
        bubbleText: "咚——配合你演出一下天旋地转…扶我一把哦",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "演技还不错吧…",
        moodDelta: 4,
        affectionDelta: 2
      )
    }
    if lower.contains("偷瞄") || lower.contains("暗中观察") || lower.contains("看看我在干嘛") {
      return SlowBrainSuggestion(
        preferredActionId: "peek.edge",
        bubbleText: "好吧，那我就正大光明从窗边瞄你一眼…",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "偷偷记下你在忙什么",
        moodDelta: 4,
        affectionDelta: 2
      )
    }
    if lower.contains("打盹") || lower.contains("去睡") || lower.contains("晚安") || lower.contains("困了") {
      return SlowBrainSuggestion(
        preferredActionId: "sleep.prone",
        bubbleText: "嗯…那我先坐地眯一小会儿，有事戳我哦…",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "电量回收中…",
        moodDelta: 4,
        affectionDelta: 2
      )
    }
    if lower.contains("坐着") || lower.contains("发呆") || lower.contains("陪工") {
      return SlowBrainSuggestion(
        preferredActionId: "sit.ledge",
        bubbleText: "好呀，我乖乖坐好托腮陪着你。",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "安安静静晃脚丫最舒服了",
        moodDelta: 4,
        affectionDelta: 2
      )
    }
    if lower.contains("雨中") || lower.contains("下雨") || lower.contains("发癫") {
      return SlowBrainSuggestion(
        preferredActionId: "action.rain_walk",
        bubbleText: "收到！这就去雨里撒欢跑一圈♪",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "踩水花好解压！",
        moodDelta: 6,
        affectionDelta: 2
      )
    }
    if lower.contains("顶胯") || lower.contains("扭胯") || lower.contains("跳舞") || lower.contains("跳个舞") || lower.contains("跳段舞") || lower.contains("扭一扭") || lower.contains("dance") {
      return SlowBrainSuggestion(
        preferredActionId: "dance.hip",
        bubbleText: "脸上毫无波澜…行吧，那勉强顶两拍给你看。",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "其实胯早就在暗中热身了…",
        moodDelta: 6,
        affectionDelta: 2
      )
    }
    if lower.contains("拽步") || lower.contains("巡街") || lower.contains("巡逻") || lower.contains("六亲不认") || lower.contains("strut") {
      return SlowBrainSuggestion(
        preferredActionId: "walk.strut",
        bubbleText: "行吧，看在你的面子上，出去巡两圈街。",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "表面是个淡人，但步子必须六亲不认…",
        moodDelta: 5,
        affectionDelta: 2
      )
    }
    if lower.contains("笑") || lower.contains("哈哈") || lower.contains("开心") || lower.contains("跳") {
      return SlowBrainSuggestion(
        preferredActionId: "emotion.laugh",
        bubbleText: "嘿嘿…那我就不装稳重啦！",
        rationale: "离线兜底（\(hint)）",
        innerMonologue: "确认安全，瞬间破防乐起来",
        moodDelta: 6,
        affectionDelta: 2
      )
    }
    return SlowBrainSuggestion(
      preferredActionId: "idle.front",
      bubbleText: "嗯…我听到了，先在桌边安静陪你。（慢脑暂未连通）",
      rationale: "离线兜底（\(hint)）",
      innerMonologue: "等接口配好了，我就能跟你聊更久啦",
      moodDelta: 1,
      affectionDelta: 1
    )
  }
}
