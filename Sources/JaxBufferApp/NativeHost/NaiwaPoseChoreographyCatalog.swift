import Foundation
import PetCore

/// Multi-stage variable-speed choreography & narrative director for all 12 60fps expansion poses.
///
/// Each pose is authored as a 3-stage dramatic arc (Fast Entry Snap → Living Dramatic Peak Hold → Snappy/Witty Exit)
/// with per-stage speed multipliers (`0.85x`–`2.15x`), organic breathing pose holds (`0.55s–1.20s`),
/// foley cues, jelly impulses, and INFP Naiwa stage bubbles answering *what she is doing, why, and what she's thinking*.
@MainActor
enum NaiwaPoseChoreographyCatalog {
  private static var variantCursor: Int = 0

  private static func pick(_ options: [String]) -> String {
    guard !options.isEmpty else { return "" }
    let line = options[variantCursor % options.count]
    variantCursor &+= 1
    return line
  }

  /// Builds a fresh multi-stage variable-speed choreography for any of the 12 expansion poses (`pose.*`),
  /// returning `nil` for non-expansion intents.
  static func choreography(
    for intentId: String,
    customEntryLine: String? = nil,
    customPeakLine: String? = nil,
    onStageEntered: (@MainActor (LayeredPetView.MultiStageClipChoreography.Stage) -> Void)? = nil
  ) -> LayeredPetView.MultiStageClipChoreography? {
    typealias Stage = LayeredPetView.MultiStageClipChoreography.Stage

    let stages: [Stage]
    switch intentId {
    // MARK: - 托腮放空 (4)
    case NaiwaExpansionPoseCatalog.chinRestStand:
      stages = [
        Stage(
          id: "entry",
          startFrame: 0,
          endFrame: 62,
          speedMultiplier: 1.55,
          holdAtEndSeconds: 0.0,
          bubbleText: customEntryLine ?? pick(["等一下，让我先理一理…", "嗯…先抬手抵住下巴想想"]),
          bubbleStyle: .thought(mood: .thinking),
          bubbleDuration: 2.0,
          foleyCue: nil,
          jellyImpulse: 0.08
        ),
        Stage(
          id: "peak",
          startFrame: 63,
          endFrame: 162,
          speedMultiplier: 0.90,
          holdAtEndSeconds: 0.95,
          bubbleText: customPeakLine ?? pick([
            "这事儿表面看着简单，实则另有隐情…",
            "我在认真思考，绝不是在发呆哦…",
            "嗯…好像哪里不对，又好像挺合理的",
          ]),
          bubbleStyle: .thought(mood: .curious),
          bubbleDuration: 2.8,
          foleyCue: nil,
          jellyImpulse: 0.0
        ),
        Stage(
          id: "exit",
          startFrame: 163,
          endFrame: 257,
          speedMultiplier: 1.50,
          holdAtEndSeconds: 0.0,
          bubbleText: pick(["算了，想不通就不内耗了！", "结论已得出：先歇会儿再说～"]),
          bubbleStyle: .speech,
          bubbleDuration: 2.2,
          foleyCue: nil,
          jellyImpulse: 0.06
        ),
      ]

    case NaiwaExpansionPoseCatalog.chinRestSquat:
      stages = [
        Stage(
          id: "entry",
          startFrame: 0,
          endFrame: 78,
          speedMultiplier: 1.55,
          holdAtEndSeconds: 0.0,
          bubbleText: customEntryLine ?? pick(["站累啦，蹲下来捧着腮帮陪你…", "噗通蹲好，换个低视角偷偷观察你"]),
          bubbleStyle: .thought(mood: .cozy),
          bubbleDuration: 2.0,
          foleyCue: .rubWarm,
          jellyImpulse: 0.14
        ),
        Stage(
          id: "peak",
          startFrame: 79,
          endFrame: 215,
          speedMultiplier: 0.92,
          holdAtEndSeconds: 1.15,
          bubbleText: customPeakLine ?? pick([
            "你认真干活的样子，其实挺有意思的…",
            "《奶蛙学》第一课：蹲稳、捧腮、歪头笑～",
            "我就蹲在这儿看着你，绝不乱说话…",
          ]),
          bubbleStyle: .thought(mood: .daydream),
          bubbleDuration: 3.0,
          foleyCue: nil,
          jellyImpulse: 0.0
        ),
        Stage(
          id: "exit",
          startFrame: 216,
          endFrame: 324,
          speedMultiplier: 1.48,
          holdAtEndSeconds: 0.0,
          bubbleText: pick(["蹲麻啦，站起来活动下小脚丫～", "好，充电一小格，起身继续守着你"]),
          bubbleStyle: .speech,
          bubbleDuration: 2.2,
          foleyCue: nil,
          jellyImpulse: 0.10
        ),
      ]

    case NaiwaExpansionPoseCatalog.chinRestProne:
      stages = [
        Stage(
          id: "entry",
          startFrame: 0,
          endFrame: 65,
          speedMultiplier: 1.50,
          holdAtEndSeconds: 0.0,
          bubbleText: customEntryLine ?? pick(["干脆趴下来当一只咸鱼奶蛙…", "双肘支好，进入桌面摊平模式"]),
          bubbleStyle: .thought(mood: .cozy),
          bubbleDuration: 2.0,
          foleyCue: .rubWarm,
          jellyImpulse: 0.16
        ),
        Stage(
          id: "peak",
          startFrame: 66,
          endFrame: 170,
          speedMultiplier: 0.88,
          holdAtEndSeconds: 1.20,
          bubbleText: customPeakLine ?? pick([
            "双脚翘起来晃呀晃…今天不想思考人生了～",
            "趴着看屏幕感觉世界都温柔了一点…",
            "桌板凉凉的，托着下巴正好放空十秒",
          ]),
          bubbleStyle: .thought(mood: .daydream),
          bubbleDuration: 3.0,
          foleyCue: nil,
          jellyImpulse: 0.0
        ),
        Stage(
          id: "exit",
          startFrame: 171,
          endFrame: 257,
          speedMultiplier: 1.45,
          holdAtEndSeconds: 0.0,
          bubbleText: pick(["好吧好吧，还是起来陪你一会儿…", "歇够啦，慢悠悠爬起来站好"]),
          bubbleStyle: .speech,
          bubbleDuration: 2.2,
          foleyCue: nil,
          jellyImpulse: 0.10
        ),
      ]

    case NaiwaExpansionPoseCatalog.cheekRest:
      stages = [
        Stage(
          id: "entry",
          startFrame: 0,
          endFrame: 68,
          speedMultiplier: 1.42,
          holdAtEndSeconds: 0.0,
          bubbleText: customEntryLine ?? pick(["诶？你刚刚是不是在看我？", "哎呀，被夸得有点不好意思了…"]),
          bubbleStyle: .thought(mood: .cozy),
          bubbleDuration: 2.0,
          foleyCue: .rubWarm,
          jellyImpulse: 0.10
        ),
        Stage(
          id: "peak",
          startFrame: 69,
          endFrame: 182,
          speedMultiplier: 0.86,
          holdAtEndSeconds: 1.05,
          bubbleText: customPeakLine ?? pick([
            "那我就乖乖歪头陪你呆一小会儿…",
            "留下的都是喜欢我的对吧～",
            "贴着脸颊笑一下，今天也要顺顺利利呀",
          ]),
          bubbleStyle: .speech,
          bubbleDuration: 2.8,
          foleyCue: nil,
          jellyImpulse: 0.0
        ),
        Stage(
          id: "exit",
          startFrame: 183,
          endFrame: 267,
          speedMultiplier: 1.42,
          holdAtEndSeconds: 0.0,
          bubbleText: pick(["咳…好了不许一直盯着看啦！", "耳朵都有点发烫了，先站回正经样子"]),
          bubbleStyle: .speech,
          bubbleDuration: 2.2,
          foleyCue: nil,
          jellyImpulse: 0.06
        ),
      ]

    // MARK: - 功夫战斗 (5)
    case NaiwaExpansionPoseCatalog.kungfu:
      stages = [
        Stage(
          id: "entry",
          startFrame: 0,
          endFrame: 72,
          speedMultiplier: 1.72,
          holdAtEndSeconds: 0.0,
          bubbleText: customEntryLine ?? pick(["别动！看我祖传奶蛙马步起手式！", "活动下筋骨，跳步扎马步——哈！"]),
          bubbleStyle: .spark,
          bubbleDuration: 1.8,
          foleyCue: .gasp,
          jellyImpulse: 0.24
        ),
        Stage(
          id: "peak",
          startFrame: 73,
          endFrame: 188,
          speedMultiplier: 1.00,
          holdAtEndSeconds: 0.90,
          bubbleText: customPeakLine ?? pick([
            "气沉丹田…上掌下拳，这下谁还敢随便戳我！",
            "稳如泰山！表面淡定，内功已经拉满十成",
            "这马步扎得够标准吧，功夫奶蛙可不是吹的",
          ]),
          bubbleStyle: .speech,
          bubbleDuration: 2.6,
          foleyCue: nil,
          jellyImpulse: 0.14
        ),
        Stage(
          id: "exit",
          startFrame: 189,
          endFrame: 297,
          speedMultiplier: 1.55,
          holdAtEndSeconds: 0.0,
          bubbleText: pick(["呼——点到为止，收功。淡定。", "练完收势，高手向来不留恋镜头"]),
          bubbleStyle: .thought(mood: .cozy),
          bubbleDuration: 2.2,
          foleyCue: nil,
          jellyImpulse: 0.08
        ),
      ]

    case NaiwaExpansionPoseCatalog.battleStance:
      stages = [
        Stage(
          id: "entry",
          startFrame: 0,
          endFrame: 66,
          speedMultiplier: 1.80,
          holdAtEndSeconds: 0.0,
          bubbleText: customEntryLine ?? pick(["警告一次！我可是认真练过的！", "双拳护胸！进入战斗警戒姿态！"]),
          bubbleStyle: .spark,
          bubbleDuration: 1.8,
          foleyCue: .gasp,
          jellyImpulse: 0.26
        ),
        Stage(
          id: "peak",
          startFrame: 67,
          endFrame: 192,
          speedMultiplier: 1.04,
          holdAtEndSeconds: 0.85,
          bubbleText: customPeakLine ?? pick([
            "别以为我圆滚滚的就好欺负！",
            "眼神锁定！有本事你再戳我一下试试？",
            "弓步蓄力中…桌面防卫全交给我！",
          ]),
          bubbleStyle: .speech,
          bubbleDuration: 2.6,
          foleyCue: nil,
          jellyImpulse: 0.14
        ),
        Stage(
          id: "exit",
          startFrame: 193,
          endFrame: 297,
          speedMultiplier: 1.55,
          holdAtEndSeconds: 0.0,
          bubbleText: pick(["…行吧，看在你没乱动的份上先放你一马", "警报解除，收拳恢复乖巧"]),
          bubbleStyle: .thought(mood: .curious),
          bubbleDuration: 2.2,
          foleyCue: nil,
          jellyImpulse: 0.08
        ),
      ]

    case NaiwaExpansionPoseCatalog.highKick:
      stages = [
        Stage(
          id: "entry",
          startFrame: 0,
          endFrame: 62,
          speedMultiplier: 1.65,
          holdAtEndSeconds: 0.0,
          bubbleText: customEntryLine ?? pick(["蹲身蓄力——看好了！", "准备起腿，清场！"]),
          bubbleStyle: .spark,
          bubbleDuration: 1.4,
          foleyCue: nil,
          jellyImpulse: 0.18
        ),
        Stage(
          id: "peak",
          startFrame: 63,
          endFrame: 145,
          speedMultiplier: 2.10,
          holdAtEndSeconds: 0.70,
          bubbleText: customPeakLine ?? pick([
            "哈呀——！接我一记绝世飞踢！",
            "看脚！把今天的烦心事一脚踢出屏幕！",
          ]),
          bubbleStyle: .spark,
          bubbleDuration: 2.2,
          foleyCue: .gasp,
          jellyImpulse: 0.34
        ),
        Stage(
          id: "exit",
          startFrame: 146,
          endFrame: 292,
          speedMultiplier: 1.48,
          holdAtEndSeconds: 0.0,
          bubbleText: pick(["呼…差点劈叉，还好本蛙柔韧性顶配！", "落地稳稳的，有没有被帅到？"]),
          bubbleStyle: .thought(mood: .laugh),
          bubbleDuration: 2.4,
          foleyCue: nil,
          jellyImpulse: 0.12
        ),
      ]

    case NaiwaExpansionPoseCatalog.shadowBox:
      stages = [
        Stage(
          id: "entry",
          startFrame: 0,
          endFrame: 70,
          speedMultiplier: 1.60,
          holdAtEndSeconds: 0.0,
          bubbleText: customEntryLine ?? pick(["把今天的 Bug 都当成空气沙袋…", "手痒了，先热身打两套空气拳"]),
          bubbleStyle: .thought(mood: .thinking),
          bubbleDuration: 1.8,
          foleyCue: nil,
          jellyImpulse: 0.16
        ),
        Stage(
          id: "peak",
          startFrame: 71,
          endFrame: 218,
          speedMultiplier: 1.92,
          holdAtEndSeconds: 0.55,
          bubbleText: customPeakLine ?? pick([
            "左直拳！右勾拳！砰砰砰全给打飞！",
            "呼哈呼哈！谁也别想挡住本蛙出拳！",
          ]),
          bubbleStyle: .spark,
          bubbleDuration: 2.4,
          foleyCue: .poke,
          jellyImpulse: 0.24
        ),
        Stage(
          id: "exit",
          startFrame: 219,
          endFrame: 317,
          speedMultiplier: 1.48,
          holdAtEndSeconds: 0.0,
          bubbleText: pick(["痛快！桌面负面能量已清零～", "呼——打完收工，精神倍儿爽！"]),
          bubbleStyle: .speech,
          bubbleDuration: 2.2,
          foleyCue: nil,
          jellyImpulse: 0.08
        ),
      ]

    case NaiwaExpansionPoseCatalog.greenGloves:
      stages = [
        Stage(
          id: "entry",
          startFrame: 0,
          endFrame: 78,
          speedMultiplier: 1.60,
          holdAtEndSeconds: 0.0,
          bubbleText: customEntryLine ?? pick(["既然你非要看真本事，那我就不客气了…", "掏出我的限定亮绿拳击手套！"]),
          bubbleStyle: .speech,
          bubbleDuration: 1.9,
          foleyCue: nil,
          jellyImpulse: 0.18
        ),
        Stage(
          id: "peak",
          startFrame: 79,
          endFrame: 195,
          speedMultiplier: 1.48,
          holdAtEndSeconds: 0.85,
          bubbleText: customPeakLine ?? pick([
            "砰！砰！桌面拳王奶蛙正式登场！",
            "碰拳两下！气场全开，眼神依旧淡定",
          ]),
          bubbleStyle: .spark,
          bubbleDuration: 2.5,
          foleyCue: .poke,
          jellyImpulse: 0.28
        ),
        Stage(
          id: "exit",
          startFrame: 196,
          endFrame: 307,
          speedMultiplier: 1.55,
          holdAtEndSeconds: 0.0,
          bubbleText: pick(["记住刚才的压迫感，下次对我客气点～", "手套收好，我依然是文明礼貌的奶蛙"]),
          bubbleStyle: .thought(mood: .cozy),
          bubbleDuration: 2.3,
          foleyCue: nil,
          jellyImpulse: 0.08
        ),
      ]

    // MARK: - 傲娇挑衅 (3)
    case NaiwaExpansionPoseCatalog.defiance:
      stages = [
        Stage(
          id: "entry",
          startFrame: 0,
          endFrame: 64,
          speedMultiplier: 1.72,
          holdAtEndSeconds: 0.0,
          bubbleText: customEntryLine ?? pick(["等等…以下犯上警告！", "招牌双指已就位，别怪我以下犯上"]),
          bubbleStyle: .spark,
          bubbleDuration: 1.7,
          foleyCue: .gasp,
          jellyImpulse: 0.22
        ),
        Stage(
          id: "peak",
          startFrame: 65,
          endFrame: 182,
          speedMultiplier: 0.92,
          holdAtEndSeconds: 1.10,
          bubbleText: customPeakLine ?? pick([
            "今天这片桌面到底听谁的，你自己心里清楚…",
            "冷漠审视中…这局我占上风，别反驳",
            "一上一下指好了，我现在气场两米八",
          ]),
          bubbleStyle: .speech,
          bubbleDuration: 2.8,
          foleyCue: nil,
          jellyImpulse: 0.08
        ),
        Stage(
          id: "exit",
          startFrame: 183,
          endFrame: 282,
          speedMultiplier: 1.75,
          holdAtEndSeconds: 0.0,
          bubbleText: pick(["咳…刚才什么都没发生，我超乖的！", "秒收手！你什么都没看见对吧？"]),
          bubbleStyle: .thought(mood: .cozy),
          bubbleDuration: 2.2,
          foleyCue: nil,
          jellyImpulse: 0.10
        ),
      ]

    case NaiwaExpansionPoseCatalog.fingerWag:
      stages = [
        Stage(
          id: "entry",
          startFrame: 0,
          endFrame: 60,
          speedMultiplier: 1.65,
          holdAtEndSeconds: 0.0,
          bubbleText: customEntryLine ?? pick(["诶诶诶，站住！", "食指一竖，听我说一句！"]),
          bubbleStyle: .spark,
          bubbleDuration: 1.6,
          foleyCue: .poke,
          jellyImpulse: 0.18
        ),
        Stage(
          id: "peak",
          startFrame: 61,
          endFrame: 176,
          speedMultiplier: 1.15,
          holdAtEndSeconds: 0.90,
          bubbleText: customPeakLine ?? pick([
            "你没资格管！本蛙想干嘛就干嘛！",
            "摇摇手指表示否定——这件事按我说的算！",
            "哼哼，抓不到我把柄的～",
          ]),
          bubbleStyle: .speech,
          bubbleDuration: 2.6,
          foleyCue: nil,
          jellyImpulse: 0.08
        ),
        Stage(
          id: "exit",
          startFrame: 177,
          endFrame: 272,
          speedMultiplier: 1.60,
          holdAtEndSeconds: 0.0,
          bubbleText: pick(["…好啦好啦，你真不生气对吧？", "嘴硬完毕，乖乖收指头～"]),
          bubbleStyle: .thought(mood: .curious),
          bubbleDuration: 2.2,
          foleyCue: nil,
          jellyImpulse: 0.06
        ),
      ]

    case NaiwaExpansionPoseCatalog.armsCrossed:
      stages = [
        Stage(
          id: "entry",
          startFrame: 0,
          endFrame: 66,
          speedMultiplier: 1.60,
          holdAtEndSeconds: 0.0,
          bubbleText: customEntryLine ?? pick(["哼，我宣布现在开始生闷气。", "双臂抱紧！暂时不想搭理你"]),
          bubbleStyle: .speech,
          bubbleDuration: 1.9,
          foleyCue: .gasp,
          jellyImpulse: 0.18
        ),
        Stage(
          id: "peak",
          startFrame: 67,
          endFrame: 196,
          speedMultiplier: 0.85,
          holdAtEndSeconds: 1.20,
          bubbleText: customPeakLine ?? pick([
            "别指望我先开口…除非你给我小零食…",
            "上眼皮已下压 50%，现在哄我还来得及",
            "哼，我不高兴的时候就是这么酷",
          ]),
          bubbleStyle: .thought(mood: .curious),
          bubbleDuration: 2.9,
          foleyCue: nil,
          jellyImpulse: 0.0
        ),
        Stage(
          id: "exit",
          startFrame: 197,
          endFrame: 297,
          speedMultiplier: 1.48,
          holdAtEndSeconds: 0.0,
          bubbleText: pick(["算了，气久了肚子饿，先原谅你一半吧…", "呼…勉为其难松手，下次注意点哦"]),
          bubbleStyle: .thought(mood: .cozy),
          bubbleDuration: 2.3,
          foleyCue: nil,
          jellyImpulse: 0.06
        ),
      ]

    default:
      return nil
    }

    return LayeredPetView.MultiStageClipChoreography(
      intentId: intentId,
      stages: stages,
      onStageEntered: onStageEntered
    )
  }
}
