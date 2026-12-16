import Foundation
import ImageIO
import PetCore

/// The ready set is final for this registry revision. Validating is never an empty-catalog verdict.
enum CatalogAvailabilityState: Equatable, Sendable {
  case validating
  case empty
  case ready(Set<String>)
}

/// Resolve ownership and safe paths on the registry's actor. Workers receive only immutable URLs
/// and metadata, never a registry, a view, or a mutable recipe cache.
private enum CatalogCandidate: Sendable {
  case clips([URL], patches: [URL], expectedCount: Int?, checkLast: Bool)
  case frames([URL])

  @MainActor
  init?(intent: String, registry: PackRegistry, formId: String, dance: Bool) {
    guard let recipe = registry.forms[formId]?.intents[intent],
          recipe.intentId == intent, recipe.channels.contains(.pose),
          registry.hasNonPluginRecipe(recipe, forFormId: formId) else { return nil }
    if dance {
      let fps = recipe.frameRate ?? 16
      guard !recipe.looping, fps.isFinite, fps >= 1 else { return nil }
      if let key = recipe.audioKey, registry.resolveAudioURL(forKey: key) == nil { return nil }
    }
    func resolve(_ names: [String]) -> [URL]? {
      let urls = names.compactMap { registry.resolveNonPluginVisualURL(named: $0) }
      return urls.count == names.count ? urls : nil
    }
    let names = recipe.resolvedClipAssets
    if !names.isEmpty {
      guard let clips = resolve(names), let patches = resolve(recipe.clipVariantPatches ?? []) else { return nil }
      self = .clips(clips, patches: patches, expectedCount: recipe.clipFrameCount, checkLast: dance)
    } else {
      guard dance, let names = recipe.frameAssets, names.count > 1, let frames = resolve(names) else { return nil }
      self = .frames(frames)
    }
  }

  /// Fast main-thread preflight while background validation is still running: never mmaps or parses
  /// uncached WebP containers on `@MainActor`, avoiding startup/menu `CLIP.OPEN onMain=1` stalls.
  func fastPreflight(generation: UInt64) -> Bool {
    switch self {
    case let .clips(urls, patches, expectedCount, _):
      var total = 0
      var allIndexed = true
      for url in urls {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) > 12 else { return false }
        if let clip = AnimatedWebPClip.cachedIfPresent(url: url, generation: generation) {
          guard clip.frameCount > 1 else { return false }
          total += clip.frameCount
          for patchURL in patches {
            guard let patchValues = try? patchURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  patchValues.isRegularFile == true, (patchValues.fileSize ?? 0) > 12 else { return false }
            if let patch = AnimatedWebPClip.cachedIfPresent(url: patchURL, generation: generation),
               !patch.canPatch(clip) {
              return false
            }
          }
        } else {
          allIndexed = false
          for patchURL in patches {
            guard let patchValues = try? patchURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  patchValues.isRegularFile == true, (patchValues.fileSize ?? 0) > 12 else { return false }
          }
        }
      }
      return !allIndexed || expectedCount == nil || expectedCount == total
    case let .frames(urls):
      return urls.allSatisfy { url in
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else { return false }
        return values.isRegularFile == true && (values.fileSize ?? 0) > 0
      }
    }
  }

  func validate(generation: UInt64, decodeSamples: Bool) -> Bool {
    switch self {
    case let .clips(urls, patches, expectedCount, checkLast):
      var total = 0
      for url in urls {
        guard let clip = AnimatedWebPClip.cached(url: url, generation: generation), clip.frameCount > 1 else {
          return false
        }
        if decodeSamples {
          // Decode a bounded 128px sample so full VP8/VP8L bitstreams are verified without inflating startup RSS.
          guard clip.decodeCGImage(at: 0, maxDimension: 128) != nil,
                !checkLast || clip.decodeCGImage(at: clip.frameCount - 1, maxDimension: 128) != nil else { return false }
        }
        for url in patches {
          guard let patch = AnimatedWebPClip.cached(url: url, generation: generation), patch.canPatch(clip),
                !decodeSamples || patch.decodeCGImage(at: clip.frameCount / 2, maxDimension: 128) != nil else { return false }
        }
        total += clip.frameCount
      }
      return expectedCount == nil || expectedCount == total
    case let .frames(urls):
      return urls.allSatisfy { url in
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) > 0,
              CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil else { return false }
        return !decodeSamples || CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
      }
    }
  }
}

@MainActor
private final class CatalogAvailabilityIndex {
  @MainActor
  final class Snapshot {
    weak var registry: PackRegistry?
    let revision: UInt64
    let formId: String
    let generation: UInt64
    let candidates: [String: CatalogCandidate]
    var state: CatalogAvailabilityState
    private var structural: [String: Bool] = [:]

    init(registry: PackRegistry, formId: String, generation: UInt64, candidates: [String: CatalogCandidate]) {
      self.registry = registry
      self.revision = registry.formAssetsRevision
      self.formId = formId
      self.generation = generation
      self.candidates = candidates
      self.state = candidates.isEmpty ? .empty : .validating
    }

    /// Existing synchronous menu and scheduled callers need a usable answer on their very first tick.
    /// Until background validation finishes, only check lightweight metadata (and already-indexed clips),
    /// never mmap-parsing WebP containers or cold-decoding frames on `@MainActor`.
    func contains(_ intent: String) -> Bool {
      switch state {
      case .empty: return false
      case .ready(let ids): return ids.contains(intent)
      case .validating:
        guard let candidate = candidates[intent] else { return false }
        if let result = structural[intent] { return result }
        let result = candidate.fastPreflight(generation: generation)
        structural[intent] = result
        return result
      }
    }

    var playable: Set<String> {
      switch state {
      case .empty: return []
      case .ready(let ids): return ids
      case .validating: return Set(candidates.keys.filter { contains($0) })
      }
    }
  }

  private var snapshots: [ObjectIdentifier: Snapshot] = [:]
  private let intents: Set<String>
  private let dance: Bool

  init(intents: Set<String>, dance: Bool) {
    self.intents = intents
    self.dance = dance
  }

  func invalidate() { snapshots.removeAll() }

  func snapshot(in registry: PackRegistry, formId: String) -> Snapshot {
    let id = ObjectIdentifier(registry)
    let generation = AnimatedWebPClip.clearGeneration
    if let cached = snapshots[id], cached.registry === registry, cached.revision == registry.formAssetsRevision,
       cached.formId == formId, cached.generation == generation { return cached }

    snapshots = snapshots.filter { $0.value.registry != nil }
    var candidates: [String: CatalogCandidate] = [:]
    if formId == "adult_naiwa" {
      let current = registry.catalog.map { catalog in
        var ids = catalog.intents.filter { dance ? $0.group == .dance || $0.group == .water : $0.group.isPose }
          .map(\.intentId)
        if !dance, let slot = catalog.reservedPose { ids.append(slot.intentId) }
        return ids
      }
      for intent in current ?? Array(intents) {
        candidates[intent] = CatalogCandidate(intent: intent, registry: registry, formId: formId, dance: dance)
      }
    }
    let snapshot = Snapshot(registry: registry, formId: formId, generation: generation, candidates: candidates)
    snapshots[id] = snapshot
    guard !candidates.isEmpty else { return snapshot }
    ConcurrentFrameDecodeScheduler.shared.schedule(priority: .speculative) { [weak snapshot, candidates] in
      var playable = Set<String>()
      for (id, candidate) in candidates {
        guard snapshot != nil, generation == AnimatedWebPClip.clearGeneration else { return }
        if autoreleasepool(invoking: { candidate.validate(generation: generation, decodeSamples: true) }) {
          playable.insert(id)
        }
      }
      DispatchQueue.main.async { [weak snapshot, playable] in
        guard let snapshot, let registry = snapshot.registry,
              snapshot.revision == registry.formAssetsRevision, generation == AnimatedWebPClip.clearGeneration else { return }
        // Invalidation or a form swap releases the old snapshot even if the numerical revision is unchanged.
        snapshot.state = playable.isEmpty ? .empty : .ready(playable)
      }
    }
    return snapshot
  }
}

/// One-shot performances available to the action picker and scheduled delivery.
enum BasicDanceCatalog {
  private static let catalog = AssetRootLocator.defaultCatalog
  static let water = catalog.intents.first { $0.group == .water }?.intentId ?? "action.offer_water"
  static let orderedDances = catalog.intents.filter { $0.audioSync?.mode == .audioClocked }
    .map { ($0.intentId, $0.title) }
  static let titles = Dictionary(uniqueKeysWithValues: orderedDances)
  static let performanceIDs = Set(catalog.intents.filter { $0.group == .water || $0.group == .dance }.map(\.intentId))
  static let extraMusicalIntents = Set(catalog.intents.filter { $0.audioSync?.mode == .accompaniment }.map(\.intentId))

  static func isMusicalIntent(_ intent: String) -> Bool {
    titles[intent] != nil || extraMusicalIntents.contains(intent)
  }

  @MainActor private static let index = CatalogAvailabilityIndex(intents: performanceIDs, dance: true)

  struct Availability {
    @MainActor
    func state(in registry: PackRegistry, formId: String) -> CatalogAvailabilityState {
      BasicDanceCatalog.availabilityState(in: registry, formId: formId)
    }

    @MainActor
    func intents(in registry: PackRegistry, formId: String) -> Set<String> {
      performances(in: registry, formId: formId).subtracting([water])
    }

    @MainActor
    func performances(in registry: PackRegistry, formId: String) -> Set<String> {
      index.snapshot(in: registry, formId: formId).playable
    }
  }

  @MainActor
  static func availabilityState(in registry: PackRegistry, formId: String) -> CatalogAvailabilityState {
    index.snapshot(in: registry, formId: formId).state
  }

  @MainActor
  static func invalidateCache() {
    index.invalidate()
    NaiwaExpansionPoseCatalog.invalidateCache()
  }

  @MainActor
  static func playableIntents(in registry: PackRegistry, formId: String) -> Set<String> {
    Availability().intents(in: registry, formId: formId)
  }

  @MainActor
  static func isPlayable(_ intent: String, in registry: PackRegistry, formId: String) -> Bool {
    performanceIDs.contains(intent) && index.snapshot(in: registry, formId: formId).contains(intent)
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

  static let orderedPoses: [(id: String, title: String, tooltip: String)] = poseOptions(AssetRootLocator.defaultCatalog)
  static let pokeCounterIntents = AssetRootLocator.defaultCatalog.pokeCounterIntents

  private static func poseOptions(_ catalog: DeclarativeCatalog) -> [(id: String, title: String, tooltip: String)] {
    var options = catalog.intents.filter(\.group.isPose).map { ($0.intentId, $0.title, $0.tooltip ?? "") }
    if let slot = catalog.reservedPose { options.append((slot.intentId, slot.menuTitle, slot.tooltip)) }
    return options
  }

  @MainActor private static let index = CatalogAvailabilityIndex(intents: Set(orderedPoses.map(\.id)), dance: false)

  @MainActor
  static func invalidateCache() { index.invalidate() }

  @MainActor
  static func availabilityState(in registry: PackRegistry, formId: String) -> CatalogAvailabilityState {
    index.snapshot(in: registry, formId: formId).state
  }

  @MainActor
  static func isPlayable(_ intent: String, in registry: PackRegistry, formId: String) -> Bool {
    index.snapshot(in: registry, formId: formId).contains(intent)
  }

  @MainActor
  static func playableOptions(in registry: PackRegistry, formId: String) -> [NaiwaQuickPerformanceOption] {
    let snapshot = index.snapshot(in: registry, formId: formId)
    return (registry.catalog.map(poseOptions) ?? orderedPoses)
      .filter { snapshot.contains($0.id) }
      .map { NaiwaQuickPerformanceOption(id: $0.id, title: $0.title) }
  }
}

extension BasicDanceCatalog {
  static let protectedUserPerformances: Set<String> = Set([
    "dance.hip", "walk.strut", "action.rain_walk", "emotion.laugh",
  ]).union(BasicDanceCatalog.performanceIDs)
}
