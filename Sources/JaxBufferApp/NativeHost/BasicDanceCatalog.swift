import Foundation
import ImageIO
import PetCore

/// One-shot performances available to the action picker and reminder delivery.
enum BasicDanceCatalog {
  static let water = "action.offer_water"
  static let orderedDances = [
    ("dance.world_abandons_me", "世界抛弃我"),
    ("dance.synchronized_crew", "齐舞"),
    ("dance.social_shuffle", "社会摇"),
    ("dance.kpop_sync", "K-pop 齐舞"),
    ("dance.shadow_flow", "影流之舞"),
    ("dance.mvp", "MVP 舞"),
    ("dance.victory", "胜利之舞"),
  ]

  static let titles = Dictionary(uniqueKeysWithValues: orderedDances)
  static let performanceIDs = Set(titles.keys).union([water])
  /// Shorter musical performances (looping hip dance & rain-walk) that carry synchronized BGM
  /// without joining the 7 long audio-clocked `orderedDances`.
  static let extraMusicalIntents: Set<String> = [
    "dance.hip",
    "action.rain_walk",
    "emotion.laugh",
  ]

  static func isMusicalIntent(_ intent: String) -> Bool {
    titles[intent] != nil || extraMusicalIntents.contains(intent)
  }

  struct Availability {
    private var key: (ObjectIdentifier, UInt64, String)?
    private var playable: Set<String> = []

    @MainActor
    mutating func intents(in registry: PackRegistry, formId: String) -> Set<String> {
      performances(in: registry, formId: formId).subtracting([water])
    }

    @MainActor
    mutating func performances(in registry: PackRegistry, formId: String) -> Set<String> {
      let currentKey = (ObjectIdentifier(registry), registry.formAssetsRevision, formId)
      if let key, key == currentKey { return playable }
      playable = performanceIDs.filter { isPlayable($0, in: registry, formId: formId) }
      key = currentKey
      return playable
    }
  }

  private struct PlayabilityCacheKey: Hashable {
    let registryId: ObjectIdentifier
    let revision: UInt64
    let formId: String
    let intent: String
  }

  @MainActor
  private static var playabilityCache: [PlayabilityCacheKey: Bool] = [:]

  @MainActor
  static func invalidateCache() {
    playabilityCache.removeAll()
    NaiwaExpansionPoseCatalog.invalidateCache()
  }

  @MainActor
  static func playableIntents(in registry: PackRegistry, formId: String) -> Set<String> {
    Set(titles.keys.filter { isPlayable($0, in: registry, formId: formId) })
  }

  @MainActor
  static func isPlayable(_ intent: String, in registry: PackRegistry, formId: String) -> Bool {
    guard formId == "adult_naiwa", performanceIDs.contains(intent) else { return false }
    let cacheKey = PlayabilityCacheKey(
      registryId: ObjectIdentifier(registry),
      revision: registry.formAssetsRevision,
      formId: formId,
      intent: intent
    )
    if let cached = playabilityCache[cacheKey] {
      return cached
    }
    let result = computePlayability(intent, in: registry, formId: formId)
    if playabilityCache.count > 128 {
      playabilityCache.removeAll(keepingCapacity: true)
    }
    playabilityCache[cacheKey] = result
    return result
  }

  @MainActor
  private static func computePlayability(_ intent: String, in registry: PackRegistry, formId: String) -> Bool {
    guard let recipe = registry.forms[formId]?.intents[intent],
          recipe.intentId == intent, recipe.channels.contains(.pose), !recipe.looping,
          (recipe.frameRate ?? 16).isFinite, (recipe.frameRate ?? 16) >= 1,
          registry.hasNonPluginRecipe(recipe, forFormId: formId) else { return false }

    if let key = recipe.audioKey, registry.resolveAudioURL(forKey: key) == nil { return false }
    let clips = recipe.resolvedClipAssets
    if !clips.isEmpty {
      var frameCount = 0
      for asset in clips {
        guard let url = registry.resolveNonPluginVisualURL(named: asset),
              let clip = AnimatedWebPClip.cached(url: url),
              clip.frameCount > 1, clip.decodeCGImage(at: 0) != nil,
              clip.decodeCGImage(at: clip.frameCount - 1) != nil else { return false }
        for path in recipe.clipVariantPatches ?? [] {
          guard let patchURL = registry.resolveNonPluginVisualURL(named: path),
                let patch = AnimatedWebPClip.cached(url: patchURL), patch.canPatch(clip),
                patch.decodeCGImage(at: clip.frameCount / 2) != nil else { return false }
        }
        frameCount += clip.frameCount
      }
      return recipe.clipFrameCount == nil || recipe.clipFrameCount == frameCount
    }
    let frames = recipe.frameAssets ?? []
    return frames.count > 1 && frames.allSatisfy { asset in
      guard let url = registry.resolveNonPluginVisualURL(named: asset),
            let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
      return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }
  }
}

/// Catalog for the 12 original-meme-accurate 60fps one-shot living expansion poses
/// grouped cleanly across 托腮放空 (4), 功夫战斗 (5), and 傲娇挑衅 (3).
/// Each entry stays strictly hidden until its reviewed 60fps transparent `.webp` asset is registered in `adult_naiwa.json`.
enum NaiwaExpansionPoseCatalog {
  // 托腮放空 (4)
  static let chinRestStand = "pose.chin_rest_stand"
  static let chinRestSquat = "pose.chin_rest_squat"
  static let chinRestProne = "pose.chin_rest_prone"
  static let cheekRest = "pose.cheek_rest"
  // 功夫战斗 (5)
  static let kungfu = "pose.kungfu"
  static let battleStance = "pose.battle_stance"
  static let highKick = "pose.high_kick"
  static let shadowBox = "pose.shadow_box"
  static let greenGloves = "pose.green_gloves"
  // 傲娇挑衅 (3)
  static let defiance = "pose.defiance"
  static let fingerWag = "pose.finger_wag"
  static let armsCrossed = "pose.arms_crossed"
  // Future unbuilt slot (stays hidden until asset exists)
  static let typingWork = "pose.typing_work"

  static let orderedPoses: [(id: String, title: String, tooltip: String)] = [
    // Row 1 · 托腮放空 (4)
    (chinRestStand, "单手托腮", "4K 原版单手抵下巴深思，表面平静内心戏排满"),
    (chinRestSquat, "蹲姿托腮", "《奶蛙学》001 经典蹲地双手捧腮歪头微笑"),
    (chinRestProne, "趴地托腮", "趴地双手捧脸、身后翘起双脚悠闲轻晃"),
    (cheekRest, "歪头托腮", "全身站姿单手轻贴腮帮温柔歪头微笑"),
    // Row 2–3 · 功夫战斗 (5) + 傲娇挑衅 (3)
    (kungfu, "功夫马步", "原版跳步扎马步，上掌下拳淡定收势"),
    (battleStance, "战斗双拳", "压眼皮怒视、弓步双拳护胸蓄势呼喝"),
    (highKick, "功夫飞踢", "蓄力单腿高抬侧踢、双掌张开热血呐喊"),
    (shadowBox, "打空气拳", "与想象中的敌人展开侧身直拳勾拳连击"),
    (greenGloves, "绿手套拳", "淡定脸甩出亮绿拳击手套胸前砰砰碰拳"),
    (defiance, "以下犯上", "原版招牌双指一上一下冷漠审视，下一秒乖巧回正"),
    (fingerWag, "单指挑衅", "傲娇昂头竖食指摇摆“你没资格管”"),
    (armsCrossed, "抱臂不爽", "双臂紧抱胸前、上眼皮下压撇嘴生闷气"),
    // Future unbuilt slot
    (typingWork, "陪我敲键盘", "认真低头狂敲空气小键盘陪你赶工，偶尔挠头叹气"),
  ]

  static let pokeCounterIntents: [String] = [
    defiance,
    fingerWag,
    armsCrossed,
    kungfu,
    battleStance,
    highKick,
    shadowBox,
    greenGloves,
  ]

  private struct PlayabilityCacheKey: Hashable {
    let registryId: ObjectIdentifier
    let revision: UInt64
    let formId: String
    let intent: String
  }

  @MainActor
  private static var playabilityCache: [PlayabilityCacheKey: Bool] = [:]

  @MainActor
  static func invalidateCache() {
    playabilityCache.removeAll()
  }

  @MainActor
  static func isPlayable(_ intent: String, in registry: PackRegistry, formId: String) -> Bool {
    guard formId == "adult_naiwa" else { return false }
    let cacheKey = PlayabilityCacheKey(
      registryId: ObjectIdentifier(registry),
      revision: registry.formAssetsRevision,
      formId: formId,
      intent: intent
    )
    if let cached = playabilityCache[cacheKey] {
      return cached
    }
    let result = computePlayability(intent, in: registry, formId: formId)
    if playabilityCache.count > 128 {
      playabilityCache.removeAll(keepingCapacity: true)
    }
    playabilityCache[cacheKey] = result
    return result
  }

  @MainActor
  private static func computePlayability(_ intent: String, in registry: PackRegistry, formId: String) -> Bool {
    guard let recipe = registry.forms[formId]?.intents[intent],
          recipe.intentId == intent,
          recipe.channels.contains(.pose),
          registry.hasNonPluginRecipe(recipe, forFormId: formId) else { return false }
    let clips = recipe.resolvedClipAssets
    guard !clips.isEmpty else { return false }
    return clips.allSatisfy { asset in
      guard let url = registry.resolveNonPluginVisualURL(named: asset),
            let clip = AnimatedWebPClip.cached(url: url) else { return false }
      return clip.frameCount > 1 && clip.decodeCGImage(at: 0) != nil
    }
  }

  @MainActor
  static func playableOptions(in registry: PackRegistry, formId: String) -> [NaiwaQuickPerformanceOption] {
    orderedPoses
      .filter { isPlayable($0.id, in: registry, formId: formId) }
      .map { NaiwaQuickPerformanceOption(id: $0.id, title: $0.title) }
  }
}
