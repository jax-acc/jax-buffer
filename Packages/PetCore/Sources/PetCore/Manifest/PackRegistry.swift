import Foundation

public enum ManifestValidator {
  /// Validates a pack manifest before activation so broken external/override packs
  /// are safely isolated with actionable diagnostics instead of crashing runtime.
  public static func validate(_ pack: CharacterPackManifest) -> [ManifestValidationIssue] {
    var issues: [ManifestValidationIssue] = []

    if pack.schemaVersion != CharacterPackManifest.supportedSchemaVersion {
      issues.append(ManifestValidationIssue(
        severity: .error,
        packId: pack.packId,
        code: "unsupported_schema_version",
        message: "Expected schemaVersion \(CharacterPackManifest.supportedSchemaVersion), got \(pack.schemaVersion)"
      ))
    }

    if pack.packId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      issues.append(ManifestValidationIssue(
        severity: .error,
        packId: pack.packId,
        code: "empty_pack_id",
        message: "Pack manifest must specify a non-empty packId"
      ))
    }

    var appearances = Array(pack.forms)
    for (formId, base) in pack.forms {
      for (id, outfit) in base.outfits {
        if id.isEmpty || id == base.outfitId || id != outfit.outfitId || outfit.outfitName?.isEmpty != false || !outfit.outfits.isEmpty {
          issues.append(ManifestValidationIssue(severity: .error, packId: pack.packId, code: "invalid_outfit",
            message: "Invalid outfit '\(id)' in form '\(formId)'"))
        }
        appearances.append((formId, outfit))
      }
    }
    for (formKey, form) in appearances {
      if formKey != form.formId {
        issues.append(ManifestValidationIssue(
          severity: .error,
          packId: pack.packId,
          code: "form_id_mismatch",
          message: "Form map key '\(formKey)' does not match formId '\(form.formId)'"
        ))
      }
      if !form.defaultIntentId.isEmpty, form.intents[form.defaultIntentId] == nil, !form.intents.isEmpty {
        issues.append(ManifestValidationIssue(
          severity: .warning,
          packId: pack.packId,
          code: "missing_default_intent",
          message: "Form '\(form.formId)' is missing defaultIntentId '\(form.defaultIntentId)'"
        ))
      }

      // Enforce path traversal safety on every declared visual asset in form recipes
      for (intentKey, recipe) in form.intents {
        let totalFrames = recipe.clipFrameCount ?? (recipe.frameAssets?.count ?? 0)
        if let start = recipe.loopStartIndex, !recipe.looping || start < 0 || start >= totalFrames {
          issues.append(ManifestValidationIssue(severity: .error, packId: pack.packId, code: "invalid_loop_start",
            message: "Form '\(form.formId)' intent '\(intentKey)' must loop from a valid frame"))
        }
        if let visual = recipe.visualAsset, !PackPathSecurity.isSafeRelativePath(visual) {
          issues.append(ManifestValidationIssue(
            severity: .error,
            packId: pack.packId,
            code: "unsafe_asset_path",
            message: "Form '\(form.formId)' intent '\(intentKey)' declares unsafe visualAsset '\(visual)'"
          ))
        }
        for frame in recipe.frameAssets ?? [] where !PackPathSecurity.isSafeRelativePath(frame) {
          issues.append(ManifestValidationIssue(
            severity: .error,
            packId: pack.packId,
            code: "unsafe_asset_path",
            message: "Form '\(form.formId)' intent '\(intentKey)' declares unsafe frameAsset '\(frame)'"
          ))
        }
        if let patches = recipe.clipVariantPatches, !patches.isEmpty,
           recipe.looping || recipe.resolvedClipAssets.count != 1 {
          issues.append(ManifestValidationIssue(severity: .error, packId: pack.packId, code: "invalid_clip_variants",
            message: "Form '\(form.formId)' intent '\(intentKey)' needs a single one-shot base clip for variants"))
        }
        for clip in recipe.declaredClipAssets where !PackPathSecurity.isSafeRelativePath(clip) {
          issues.append(ManifestValidationIssue(
            severity: .error,
            packId: pack.packId,
            code: "unsafe_asset_path",
            message: "Form '\(form.formId)' intent '\(intentKey)' declares unsafe clipAsset '\(clip)'"
          ))
        }
      }

      // Enforce path traversal safety on declared live eye rig eyeless asset
      if let liveEyes = form.liveEyes, !PackPathSecurity.isSafeRelativePath(liveEyes.eyelessAsset) {
        issues.append(ManifestValidationIssue(
          severity: .error,
          packId: pack.packId,
          code: "unsafe_live_eye_asset_path",
          message: "Form '\(form.formId)' liveEyes declares unsafe eyelessAsset '\(liveEyes.eyelessAsset)'"
        ))
      }

      // Enforce path traversal safety on declared living-idle expression & blink plates
      if let livingIdle = form.livingIdle {
        for assetPath in livingIdle.allAssetPaths() where !PackPathSecurity.isSafeRelativePath(assetPath) {
          issues.append(ManifestValidationIssue(
            severity: .error,
            packId: pack.packId,
            code: "unsafe_living_idle_asset_path",
            message: "Form '\(form.formId)' livingIdle declares unsafe asset '\(assetPath)'"
          ))
        }
      }

      // Enforce path traversal safety on declared 3D model asset
      if let modelAsset = form.model3D?.modelAsset, !PackPathSecurity.isSafeRelativePath(modelAsset) {
        issues.append(ManifestValidationIssue(
          severity: .error,
          packId: pack.packId,
          code: "unsafe_model3d_asset_path",
          message: "Form '\(form.formId)' model3D declares unsafe modelAsset '\(modelAsset)'"
        ))
      }

      // Enforce path traversal safety on optional custom cursor & energy droplet override assets
      if let overrides = form.visualOverrides {
        let candidates: [(label: String, path: String?)] = [
          ("touchCursor", overrides.touchCursor?.asset),
          ("grabCursor", overrides.grabCursor?.asset),
          ("energyDropletAsset", overrides.energyDropletAsset),
        ]
        for (label, maybePath) in candidates {
          if let rel = maybePath, !PackPathSecurity.isSafeRelativePath(rel) {
            issues.append(ManifestValidationIssue(
              severity: .error,
              packId: pack.packId,
              code: "unsafe_visual_override_path",
              message: "Form '\(form.formId)' visualOverrides.\(label) declares unsafe path '\(rel)'"
            ))
          }
        }
      }

      // Enforce path traversal safety on every declared transition intermediate frame
      for trans in form.transitions {
        if trans.frameRate <= 0 {
          issues.append(ManifestValidationIssue(
            severity: .warning,
            packId: pack.packId,
            code: "invalid_transition_frame_rate",
            message: "Form '\(form.formId)' transition '\(trans.fromIntent)->\(trans.toIntent)' has non-positive frameRate \(trans.frameRate)"
          ))
        }
        for frame in trans.viaFrames where !PackPathSecurity.isSafeRelativePath(frame) {
          issues.append(ManifestValidationIssue(
            severity: .error,
            packId: pack.packId,
            code: "unsafe_transition_asset_path",
            message: "Form '\(form.formId)' transition '\(trans.fromIntent)->\(trans.toIntent)' declares unsafe viaFrame '\(frame)'"
          ))
        }
        for seg in trans.segments {
          if seg.frameRate <= 0 {
            issues.append(ManifestValidationIssue(
              severity: .warning,
              packId: pack.packId,
              code: "invalid_transition_frame_rate",
              message: "Form '\(form.formId)' transition segment '\(seg.label)' has non-positive frameRate \(seg.frameRate)"
            ))
          }
          for frame in seg.frames where !PackPathSecurity.isSafeRelativePath(frame) {
            issues.append(ManifestValidationIssue(
              severity: .error,
              packId: pack.packId,
              code: "unsafe_transition_asset_path",
              message: "Form '\(form.formId)' transition segment '\(seg.label)' declares unsafe frame '\(frame)'"
            ))
          }
          if let clip = seg.clipAsset, !PackPathSecurity.isSafeRelativePath(clip) {
            issues.append(ManifestValidationIssue(
              severity: .error,
              packId: pack.packId,
              code: "unsafe_transition_asset_path",
              message: "Form '\(form.formId)' transition segment '\(seg.label)' declares unsafe clipAsset '\(clip)'"
            ))
          }
        }
      }

      // Detect cycles in fallbackIntents
      for startIntent in form.fallbackIntents.keys {
        var visited: Set<String> = [startIntent]
        var cursor = form.fallbackIntents[startIntent]
        while let next = cursor {
          if visited.contains(next) {
            issues.append(ManifestValidationIssue(
              severity: .error,
              packId: pack.packId,
              code: "fallback_cycle",
              message: "Form '\(form.formId)' has cyclic fallbackIntents involving '\(next)'"
            ))
            break
          }
          visited.insert(next)
          cursor = form.fallbackIntents[next]
        }
      }

      // Zero-miss PoseRig coverage enforcement: whenever a form adopts `poseRigs`,
      // EVERY visual sprite referenced by intents/transitions/liveEyes MUST have an explicit rig entry!
      if !form.poseRigs.isEmpty {
        for spriteName in form.allReferencedVisualAssets().sorted() {
          if form.poseRigs[spriteName] == nil {
            issues.append(ManifestValidationIssue(
              severity: .error,
              packId: pack.packId,
              code: "uncalibrated_pose_rig",
              message: "Form '\(form.formId)' sprite '\(spriteName)' is missing a poseRigs calibration entry"
            ))
          }
        }
        // Also validate inheritFrom references & detect inheritance cycles
        for (spriteKey, rig) in form.poseRigs {
          var seen: Set<String> = [spriteKey]
          var nextParent = rig.inheritFrom
          while let parentKey = nextParent {
            let parentBase = (parentKey as NSString).lastPathComponent
            guard let parentRig = form.poseRigs[parentKey] ?? form.poseRigs[parentBase] else {
              issues.append(ManifestValidationIssue(
                severity: .error,
                packId: pack.packId,
                code: "invalid_pose_rig_inheritance",
                message: "Form '\(form.formId)' poseRig '\(spriteKey)' inherits from unknown rig '\(parentKey)'"
              ))
              break
            }
            if seen.contains(parentBase) {
              issues.append(ManifestValidationIssue(
                severity: .error,
                packId: pack.packId,
                code: "cyclic_pose_rig_inheritance",
                message: "Form '\(form.formId)' poseRig '\(spriteKey)' has cyclic inheritFrom involving '\(parentKey)'"
              ))
              break
            }
            seen.insert(parentBase)
            nextParent = parentRig.inheritFrom
          }
        }
        // Cross-Stage Appearance Continuity Gate:
        // Resting window-parasite pose (`parasite.sidePeek`) MUST preserve character wearables
        // instead of blanket-hiding all slots with `["*"]`.
        if let sidePeekAsset = form.intents["parasite.sidePeek"]?.visualAsset,
           let sideRig = form.resolvedPoseRig(forAsset: sidePeekAsset),
           sideRig.hiddenSlots.contains("*") {
          issues.append(ManifestValidationIssue(
            severity: .error,
            packId: pack.packId,
            code: "parasite_blanket_hidden_slots",
            message: "Form '\(form.formId)' window-parasite pose '\(sidePeekAsset)' must not blanket-hide all wearables with hiddenSlots:[\"*\"]"
          ))
        }
        // Physical Scale Consistency Gate: verify every explicit scaleFactor & baselineY is sane!
        for (spriteKey, rig) in form.poseRigs {
          if let sf = rig.scaleFactor, (sf <= 0.25 || sf > 2.5) {
            issues.append(ManifestValidationIssue(
              severity: .error,
              packId: pack.packId,
              code: "invalid_pose_scale_factor",
              message: "Form '\(form.formId)' poseRig '\(spriteKey)' has out-of-range scaleFactor=\(sf) (must be 0.25...2.5)"
            ))
          }
          if let by = rig.baselineY, (by < -0.25 || by > 0.45) {
            issues.append(ManifestValidationIssue(
              severity: .error,
              packId: pack.packId,
              code: "invalid_pose_baseline_y",
              message: "Form '\(form.formId)' poseRig '\(spriteKey)' has out-of-range baselineY=\(by)"
            ))
          }
        }
      }

      // Smooth State Transition Matrix Gate:
      // Every form with multiple sprites & a transition table must forbid hard 0-frame cuts (`blendDuration < 0.05`)
      // and when `transitions` is declared alongside `poseRigs`, must include a universal `"*" -> "*"` catch-all rule!
      for tr in form.transitions where tr.blendDuration < 0.05 {
        issues.append(ManifestValidationIssue(
          severity: .error,
          packId: pack.packId,
          code: "hard_cut_transition",
          message: "Form '\(form.formId)' transition '\(tr.fromIntent) -> \(tr.toIntent)' blendDuration=\(tr.blendDuration)s must be >= 0.05s to prevent blinking snaps"
        ))
      }
      if !form.poseRigs.isEmpty && form.allReferencedVisualAssets().count > 1 && !form.transitions.isEmpty {
        let hasUniversalCatchAll = form.transitions.contains { $0.fromIntent == "*" && $0.toIntent == "*" }
        if !hasUniversalCatchAll {
          issues.append(ManifestValidationIssue(
            severity: .error,
            packId: pack.packId,
            code: "incomplete_transition_matrix",
            message: "Form '\(form.formId)' transition matrix must include a universal '* -> *' fallback transition rule so no state change ever hard-snaps"
          ))
        }
      }
    }

    // Validate wearable attachment catalog entries & enforce path traversal security
    for (attKey, att) in pack.attachments {
      if attKey != att.itemId {
        issues.append(ManifestValidationIssue(
          severity: .error,
          packId: pack.packId,
          code: "attachment_id_mismatch",
          message: "Attachment map key '\(attKey)' does not match itemId '\(att.itemId)'"
        ))
      }
      if !PackPathSecurity.isSafeRelativePath(att.asset) {
        issues.append(ManifestValidationIssue(
          severity: .error,
          packId: pack.packId,
          code: "unsafe_attachment_asset_path",
          message: "Attachment '\(att.itemId)' declares unsafe asset path '\(att.asset)'"
        ))
      }
      if att.widthRatio <= 0.01 {
        issues.append(ManifestValidationIssue(
          severity: .error,
          packId: pack.packId,
          code: "invalid_attachment_width_ratio",
          message: "Attachment '\(att.itemId)' widthRatio must be > 0.01, got \(att.widthRatio)"
        ))
      }
    }

    for (audioKey, relPath) in pack.audioFiles where !PackPathSecurity.isSafeRelativePath(relPath) {
      issues.append(ManifestValidationIssue(
        severity: .error,
        packId: pack.packId,
        code: "unsafe_audio_path",
        message: "Audio key '\(audioKey)' declares unsafe path '\(relPath)'"
      ))
    }

    for (themeKey, theme) in pack.themes {
      if themeKey != theme.themeId {
        issues.append(ManifestValidationIssue(
          severity: .error,
          packId: pack.packId,
          code: "theme_id_mismatch",
          message: "Theme map key '\(themeKey)' does not match themeId '\(theme.themeId)'"
        ))
      }
      if let emptyAsset = theme.emptyStateAsset, !PackPathSecurity.isSafeRelativePath(emptyAsset) {
        issues.append(ManifestValidationIssue(
          severity: .error,
          packId: pack.packId,
          code: "unsafe_theme_asset_path",
          message: "Theme '\(theme.themeId)' declares unsafe emptyStateAsset '\(emptyAsset)'"
        ))
      }
    }

    if let graph = pack.progression {
      if !pack.forms.isEmpty && pack.forms[graph.initialFormId] == nil {
        issues.append(ManifestValidationIssue(
          severity: .warning,
          packId: pack.packId,
          code: "unknown_initial_form",
          message: "Progression initialFormId '\(graph.initialFormId)' is not defined in this pack"
        ))
      }
      for edge in graph.transitions {
        if !pack.forms.isEmpty && (pack.forms[edge.fromFormId] == nil || pack.forms[edge.toFormId] == nil) {
          issues.append(ManifestValidationIssue(
            severity: .warning,
            packId: pack.packId,
            code: "progression_unknown_form",
            message: "Transition '\(edge.id)' references form outside this pack (\(edge.fromFormId) -> \(edge.toFormId))"
          ))
        }
      }
    }

    return issues
  }
}

public struct RegisteredPack: Sendable {
  public let layer: PackLayer
  public let manifest: CharacterPackManifest
  public let rootDirectory: URL?
  // An in-memory pack may borrow another pack's media directory. It never declares
  // the JSON catalogs found in that directory.
  fileprivate var directoryBacked = false

  public init(layer: PackLayer, manifest: CharacterPackManifest, rootDirectory: URL? = nil) {
    self.layer = layer
    self.manifest = manifest
    self.rootDirectory = rootDirectory
  }
}

/// Layered JSON pack loader and semantic capability resolver.
@MainActor
public final class PackRegistry {
  private var registeredPacks: [RegisteredPack] = []
  private var inMemoryPacks: [RegisteredPack] = []
  private var directorySources: [(layer: PackLayer, url: URL)] = []
  private var pluginPacks: [String: RegisteredPack] = [:]
  private var directoryBackedPluginIds: Set<String> = []
  private var pluginPackRoots: [String: URL] = [:]
  private var canonicalPluginPackRootPrefixes: [(moduleId: String, prefix: String)] = []
  private var cachedPluginOwnerByPath: [String: String?] = [:]
  private var reloadIssues: [ManifestValidationIssue] = []
  /// Set by the host before registering the distributed pack. External layers never supply it.
  public var verifyBuiltinCatalog: CatalogLoader.IntegrityCheck?
  public private(set) var catalog: DeclarativeCatalog?

  private var orderedPluginPacks: [RegisteredPack] {
    pluginPacks.keys.sorted().compactMap { pluginPacks[$0] }
  }

  public private(set) var baseForms: [String: FormManifest] = [:]
  private var outfitPreferences: [String: String] = [:]

  public func applyOutfits(_ preferences: [String: String]) {
    guard outfitPreferences != preferences else { return }
    outfitPreferences = preferences
    refreshEffectiveForms()
    refreshCatalog()
  }

  private func refreshEffectiveForms() {
    formAssetsRevision &+= 1
    forms = baseForms.mapValues { base in
      if let choice = outfitPreferences[base.formId] {
        if choice == base.outfitId { return base }
        if let selected = base.outfits[choice] { return selected }
      }
      return base.defaultOutfitId.flatMap { base.outfits[$0] } ?? base
    }
  }

  public private(set) var forms: [String: FormManifest] = [:]
  /// Changes when packs are merged or effective outfits change.
  public private(set) var formAssetsRevision: UInt64 = 0
  public private(set) var attachments: [String: AttachmentItemSpec] = [:]
  public private(set) var themes: [String: UIThemeManifest] = [:]
  public private(set) var dialogueCatalog: [String: [DialogueEntry]] = [:]
  public private(set) var audioFiles: [String: String] = [:]
  private var audioOwners: [String: String] = [:]
  public private(set) var progressionGraph: ProgressionGraph = ProgressionGraph()
  public private(set) var defaultPolicy: PolicyConfig = PolicyConfig()
  public private(set) var validationIssues: [ManifestValidationIssue] = []

  public let dialogueProvider: any DialogueProvider
  public let audioResolver: any AudioAssetResolver

  public init(
    dialogueProvider: any DialogueProvider = ManifestDialogueProvider(),
    audioResolver: any AudioAssetResolver = LayeredAudioAssetResolver()
  ) {
    self.dialogueProvider = dialogueProvider
    self.audioResolver = audioResolver
  }

  public func registerInMemoryPack(_ manifest: CharacterPackManifest, layer: PackLayer, rootDirectory: URL? = nil) {
    registeredPacks.removeAll { $0.manifest.packId == manifest.packId && $0.layer == layer }
    inMemoryPacks.removeAll { $0.manifest.packId == manifest.packId && $0.layer == layer }
    let pack = RegisteredPack(layer: layer, manifest: manifest, rootDirectory: rootDirectory)
    registeredPacks.append(pack)
    inMemoryPacks.append(pack)
    rebuildMergedState()
  }

  public func registerPackDirectory(_ url: URL, layer: PackLayer) {
    directorySources.removeAll { $0.url == url && $0.layer == layer }
    directorySources.append((layer: layer, url: url))
    reloadAll()
  }

  @discardableResult
  public func registerPluginPack(moduleId: String, directory: URL) -> Bool {
    guard PackPathSecurity.isSafePluginModuleId(moduleId),
          let manifest = try? Self.loadManifestFromDirectory(directory),
          mountPluginPack(moduleId: moduleId, manifest: manifest, rootDirectory: directory) else { return false }
    directoryBackedPluginIds.insert(moduleId)
    rebuildMergedState()
    return true
  }

  public func registerInMemoryPluginPack(
    moduleId: String, manifest: CharacterPackManifest, rootDirectory: URL? = nil
  ) {
    guard mountPluginPack(moduleId: moduleId, manifest: manifest, rootDirectory: rootDirectory) else { return }
    directoryBackedPluginIds.remove(moduleId)
    rebuildMergedState()
  }

  private func mountPluginPack(
    moduleId: String, manifest: CharacterPackManifest, rootDirectory: URL?
  ) -> Bool {
    guard PackPathSecurity.isSafePluginModuleId(moduleId),
          !ManifestValidator.validate(manifest).contains(where: { $0.severity == .error }) else { return false }
    pluginPacks[moduleId] = RegisteredPack(layer: .pluginOverlay, manifest: manifest, rootDirectory: rootDirectory)
    pluginPackRoots[moduleId] = rootDirectory
    rebuildCanonicalPluginPackRootPrefixes()
    return true
  }

  public func unregisterPluginPack(moduleId: String) {
    guard pluginPacks.removeValue(forKey: moduleId) != nil else { return }
    pluginPackRoots.removeValue(forKey: moduleId)
    rebuildCanonicalPluginPackRootPrefixes()
    directoryBackedPluginIds.remove(moduleId)
    rebuildMergedState()
  }

  private func rebuildCanonicalPluginPackRootPrefixes() {
    cachedPluginOwnerByPath.removeAll(keepingCapacity: true)
    canonicalPluginPackRootPrefixes = pluginPackRoots.keys.sorted().compactMap { moduleId in
      guard let root = pluginPackRoots[moduleId] else { return nil }
      let canonical = PackPathSecurity.canonicalRootDirectory(root).path
      let prefix = canonical.hasSuffix("/") ? canonical : canonical + "/"
      return (moduleId: moduleId, prefix: prefix)
    }
  }

  public var pluginPackRootEntries: [(moduleId: String, rootDirectory: URL)] {
    pluginPackRoots.keys.sorted().compactMap { moduleId in
      pluginPackRoots[moduleId].map { (moduleId: moduleId, rootDirectory: $0) }
    }
  }

  public func isPluginPackMounted(moduleId: String) -> Bool {
    pluginPacks[moduleId] != nil
  }

  public func pluginPackRootDirectory(moduleId: String) -> URL? {
    pluginPackRoots[moduleId]
  }

  public func pluginOwnedIntentIds(moduleId: String, forFormId formId: String) -> Set<String> {
    guard let form = pluginPacks[moduleId]?.manifest.forms[formId] else { return [] }
    return ([form] + Array(form.outfits.values))
      .reduce(into: Set<String>()) { result, variant in
        result.formUnion(variant.intents.keys)
        result.formUnion(variant.fallbackIntents.keys)
      }
  }

  public func pluginAudioFiles(moduleId: String) -> [String: String] {
    pluginPacks[moduleId]?.manifest.audioFiles ?? [:]
  }

  /// Hot-reloads all registered JSON pack directories and re-merges override layers.
  public func reloadAll() {
    var loaded = inMemoryPacks
    var issues: [ManifestValidationIssue] = []

    for source in directorySources {
      do {
        if let manifest = try Self.loadManifestFromDirectory(source.url) {
          var pack = RegisteredPack(layer: source.layer, manifest: manifest, rootDirectory: source.url)
          pack.directoryBacked = true
          loaded.append(pack)
        }
      } catch {
        issues.append(ManifestValidationIssue(
          severity: .error,
          packId: source.url.lastPathComponent,
          code: "pack_decode_failed",
          message: "Failed to load JSON pack at \(source.url.lastPathComponent): \(error.localizedDescription)"
        ))
      }
    }

    registeredPacks = loaded
    reloadIssues = issues
    for moduleId in directoryBackedPluginIds.sorted() {
      if let root = pluginPackRoots[moduleId], let manifest = try? Self.loadManifestFromDirectory(root) {
        // A failed reload leaves the previously validated mount available.
        _ = mountPluginPack(moduleId: moduleId, manifest: manifest, rootDirectory: root)
      }
    }
    rebuildMergedState()
  }

  public var prioritizedAssetDirectories: [URL] {
    (registeredPacks + Array(orderedPluginPacks.reversed()))
      .sorted { $0.layer > $1.layer }
      .compactMap(\.rootDirectory)
  }

  public var prioritizedNonPluginAssetDirectories: [URL] {
    registeredPacks.filter { $0.layer != .pluginOverlay }
      .sorted { $0.layer > $1.layer }
      .compactMap(\.rootDirectory)
  }

  public var availableThemes: [UIThemeManifest] {
    let list = Array(themes.values)
    if list.isEmpty { return [.fallbackMidnight] }
    return list.sorted { lhs, rhs in
      if lhs.themeId == "midnight_frog" { return true }
      if rhs.themeId == "midnight_frog" { return false }
      return lhs.themeId < rhs.themeId
    }
  }

  public func resolveTheme(id: String) -> UIThemeManifest {
    themes[id] ?? themes["midnight_frog"] ?? themes.values.first ?? .fallbackMidnight
  }

  /// Returns all wearable accessories compatible with the given form (sorted deterministically by slot & displayName).
  public func compatibleAttachments(forFormId formId: String) -> [AttachmentItemSpec] {
    guard let form = forms[formId] else { return [] }
    return attachments.values
      .filter { $0.isCompatible(withForm: form) }
      .sorted { lhs, rhs in
        if lhs.slotId != rhs.slotId { return lhs.slotId < rhs.slotId }
        return lhs.itemId < rhs.itemId
      }
  }

  /// Resolves an attachment item by itemId or asset filename.
  public func attachmentSpec(matching idOrAsset: String) -> AttachmentItemSpec? {
    if let direct = attachments[idOrAsset] { return direct }
    let base = (idOrAsset as NSString).lastPathComponent
    return attachments.values.first { $0.itemId == base || ($0.asset as NSString).lastPathComponent == base }
  }

  public func resolveSafeVisualURL(named name: String) -> URL? {
    if name.hasPrefix("plugin://") {
      guard let (moduleId, relativePath) = PackPathSecurity.parsePluginAssetURI(name),
            let root = pluginPackRoots[moduleId] else { return nil }
      return Self.resolveVisualURL(named: relativePath, in: [root])
    }
    return Self.resolveVisualURL(named: name, in: prioritizedAssetDirectories)
  }

  public func hasNonPluginRecipe(_ recipe: PerformanceRecipe, forFormId formId: String) -> Bool {
    registeredPacks.contains { pack in
      guard pack.layer != .pluginOverlay, let form = pack.manifest.forms[formId] else { return false }
      return form.intents[recipe.intentId] == recipe || form.outfits.values.contains { $0.intents[recipe.intentId] == recipe }
    }
  }

  public func resolveNonPluginVisualURL(named name: String) -> URL? {
    guard !name.hasPrefix("plugin://"), let url = resolveSafeVisualURL(named: name),
          url == Self.resolveVisualURL(named: name, in: prioritizedNonPluginAssetDirectories) else { return nil }
    return url
  }

  private static func resolveVisualURL(named name: String, in directories: [URL]) -> URL? {
    let canonicalDirs = directories.map(PackPathSecurity.canonicalRootDirectory)
    return PackPathSecurity.resolveRegularVisualFile(named: name, inCanonicalDirectories: canonicalDirs)
  }

  public func resolveAudioURL(forKey key: String) -> URL? {
    let path = key.hasPrefix("plugin://") ? key : (audioFiles[key] ?? key)
    if path.hasPrefix("plugin://") {
      guard let (moduleId, relativePath) = PackPathSecurity.parsePluginAssetURI(path),
            let root = pluginPackRoots[moduleId] else { return nil }
      return LayeredAudioAssetResolver.resolveMappedAudioURL(relativePath, inside: root)
    }
    if let owner = audioOwners[key] {
      guard let root = pluginPackRoots[owner] else { return nil }
      return LayeredAudioAssetResolver.resolveMappedAudioURL(path, inside: root)
    }
    return audioResolver.resolveAudioURL(
      forKey: key, audioFiles: audioFiles, searchDirectories: prioritizedAssetDirectories
    )
  }

  public func pluginAudioOwner(for url: URL) -> String? {
    guard url.isFileURL, !canonicalPluginPackRootPrefixes.isEmpty else { return nil }
    let rawPath = url.path
    if let cached = cachedPluginOwnerByPath[rawPath] {
      return cached
    }
    let path = url.standardizedFileURL.resolvingSymlinksInPath().path
    let owner = canonicalPluginPackRootPrefixes.first { path.hasPrefix($0.prefix) }?.moduleId
    if cachedPluginOwnerByPath.count >= 512 {
      cachedPluginOwnerByPath.removeAll(keepingCapacity: true)
    }
    cachedPluginOwnerByPath[rawPath] = owner
    return owner
  }

  /// Resolves a declarative pose-to-pose transition rule:
  /// `exact direct > exact reversible reverse > BFS shortest multi-hop graph route > wildcard-to > wildcard-from > universal`
  /// so renderers bridge any pair of states smoothly via hub-and-spoke transition chains without O(N^2) clip explosion.
  public func resolveTransition(
    from fromIntent: String?,
    to toIntent: String,
    forFormId formId: String
  ) -> PoseTransitionSpec? {
    guard let form = forms[formId] ?? forms.values.first, !form.transitions.isEmpty else {
      return nil
    }
    if let fromIntent, fromIntent != toIntent {
      // 1. Exact direct edge
      if let exact = form.transitions.first(where: { $0.fromIntent == fromIntent && $0.toIntent == toIntent }) {
        return PoseTransitionSpec(
          fromIntent: exact.fromIntent,
          toIntent: exact.toIntent,
          viaFrames: exact.viaFrames,
          frameRate: exact.frameRate,
          blendDuration: exact.blendDuration,
          curve: exact.curve,
          springImpulse: exact.springImpulse,
          preserveMomentum: exact.preserveMomentum,
          clipLabel: exact.clipLabel,
          reverseClipLabel: exact.reverseClipLabel,
          reversible: exact.reversible,
          segments: exact.resolvedSegments,
          routedPath: [fromIntent, toIntent]
        )
      }
      // 2. Exact reversible reverse edge
      if let rev = form.transitions.first(where: { $0.reversible && $0.fromIntent == toIntent && $0.toIntent == fromIntent }) {
        return rev.reversedTransition()
      }
      // 3. BFS shortest multi-hop route across concrete directed edges (including reversible edges)
      if let routed = resolveMultiHopTransition(from: fromIntent, to: toIntent, in: form.transitions) {
        return routed
      }
    }
    if let wildcardFrom = form.transitions.first(where: { $0.fromIntent == "*" && $0.toIntent == toIntent }) {
      return wildcardFrom
    }
    if let fromIntent,
       let wildcardTo = form.transitions.first(where: { $0.fromIntent == fromIntent && $0.toIntent == "*" }) {
      return wildcardTo
    }
    if let universal = form.transitions.first(where: { $0.fromIntent == "*" && $0.toIntent == "*" }) {
      return universal
    }
    return nil
  }

  private func resolveMultiHopTransition(
    from start: String,
    to goal: String,
    in transitions: [PoseTransitionSpec]
  ) -> PoseTransitionSpec? {
    // Build directed adjacency list of concrete non-wildcard edges (forward + reversible reverse)
    var adj: [String: [PoseTransitionSpec]] = [:]
    for tr in transitions where tr.fromIntent != "*" && tr.toIntent != "*" && tr.fromIntent != tr.toIntent {
      adj[tr.fromIntent, default: []].append(tr)
      if tr.reversible {
        adj[tr.toIntent, default: []].append(tr.reversedTransition())
      }
    }
    guard adj[start] != nil else { return nil }

    var visited: Set<String> = [start]
    var queue: [(node: String, edges: [PoseTransitionSpec], nodes: [String])] = [(start, [], [start])]
    var head = 0

    while head < queue.count {
      let current = queue[head]
      head += 1
      guard let outgoing = adj[current.node] else { continue }
      for edge in outgoing {
        let nextNode = edge.toIntent
        guard !visited.contains(nextNode) else { continue }
        // Never detour through midair pickup/crash states as intermediate transit hops when returning to ground states!
        if nextNode != goal && (nextNode == "pickup.flail" || nextNode == "pickup.fall") {
          continue
        }
        let nextEdges = current.edges + [edge]
        let nextNodes = current.nodes + [nextNode]
        if nextNode == goal {
          let allSegments = nextEdges.flatMap(\.resolvedSegments)
          let allFrames = allSegments.flatMap(\.frames)
          let combinedLabel = allSegments.map(\.label).filter { !$0.isEmpty }.joined(separator: " → ")
          let firstEdge = nextEdges.first!
          return PoseTransitionSpec(
            fromIntent: start,
            toIntent: goal,
            viaFrames: allFrames,
            frameRate: firstEdge.frameRate,
            blendDuration: firstEdge.blendDuration,
            curve: firstEdge.curve,
            springImpulse: nextEdges.map(\.springImpulse).max() ?? 0.0,
            preserveMomentum: nextEdges.allSatisfy(\.preserveMomentum),
            clipLabel: combinedLabel.isEmpty ? nil : combinedLabel,
            reverseClipLabel: nil,
            reversible: false,
            segments: allSegments,
            routedPath: nextNodes
          )
        }
        visited.insert(nextNode)
        queue.append((nextNode, nextEdges, nextNodes))
      }
    }
    return nil
  }

  /// Resolves a semantic intent for a specific form, following `fallbackIntents`
  /// and ultimately `defaultIntentId` so higher-layer scenarios never hardcode form checks.
  public func preferredIntent(_ intent: String, fallback: String?, formId: String) -> String {
    guard let fallback, let form = forms[formId] else { return intent }
    return form.intents[intent] != nil || form.fallbackIntents[intent] != nil ? intent : fallback
  }

  public func resolvePerformance(
    intentId: String,
    forFormId formId: String,
    actorId: String = ActorRef.primaryPet.id,
    variables: [String: JSONValue] = [:],
    audioAllowed: Bool = true
  ) -> ResolvedPerformance? {
    guard let form = forms[formId] ?? forms.values.first else { return nil }

    var currentIntent = intentId
    var visited: Set<String> = [intentId]
    var didFallback = false

    while form.intents[currentIntent] == nil {
      guard let next = form.fallbackIntents[currentIntent], !visited.contains(next) else {
        break
      }
      visited.insert(next)
      currentIntent = next
      didFallback = true
    }

    let recipe: PerformanceRecipe
    let resolvedIntent: String
    if let direct = form.intents[currentIntent] {
      recipe = direct
      resolvedIntent = currentIntent
    } else if let def = form.intents[form.defaultIntentId] {
      recipe = def
      resolvedIntent = form.defaultIntentId
      didFallback = true
    } else if let any = form.intents.values.first {
      recipe = any
      resolvedIntent = any.intentId
      didFallback = true
    } else {
      return nil
    }

    let resolvedText: String? = recipe.dialogueKey.flatMap { key in
      dialogueProvider.resolveText(forKey: key, variables: variables, catalog: dialogueCatalog)
    }
    let resolvedAudio = audioAllowed ? recipe.audioKey.flatMap(resolveAudioURL(forKey:)) : nil

    return ResolvedPerformance(
      actorId: actorId,
      formId: form.formId,
      requestedIntent: intentId,
      resolvedIntent: resolvedIntent,
      didFallback: didFallback,
      recipe: recipe,
      resolvedText: resolvedText,
      resolvedAudioURL: resolvedAudio,
      audioAllowed: audioAllowed,
      assetBaseDirectories: prioritizedAssetDirectories
    )
  }

  private func rebuildMergedState() {
    catalogPacks.removeAll(keepingCapacity: true)
    var allIssues = reloadIssues
    var mergedForms: [String: FormManifest] = [:]
    var mergedAttachments: [String: AttachmentItemSpec] = [:]
    var mergedThemes: [String: UIThemeManifest] = [:]
    var mergedDialogue: [String: [DialogueEntry]] = [:]
    var mergedAudio: [String: String] = [:]
    var mergedAudioOwners: [String: String] = [:]
    var mergedProgression = ProgressionGraph()
    var mergedPolicy = PolicyConfig()

    // Apply from lowest precedence (builtIn) to highest precedence (userOverride)
    let layers = registeredPacks.map { (owner: String?.none, pack: $0) } +
      pluginPacks.keys.sorted().compactMap { id in pluginPacks[id].map { (owner: Optional(id), pack: $0) } }
    for (owner, item) in layers.sorted(by: { $0.pack.layer < $1.pack.layer }) {
      let issues = ManifestValidator.validate(item.manifest)
      allIssues.append(contentsOf: issues)
      let hasFatalError = issues.contains { $0.severity == .error }
      if hasFatalError {
        // Isolate invalid pack so valid lower layers keep running safely!
        continue
      }
      catalogPacks.append((owner, item))

      for (formId, incomingForm) in item.manifest.forms {
        if let existing = mergedForms[formId] {
          mergedForms[formId] = Self.mergeForm(base: existing, override: incomingForm)
        } else {
          mergedForms[formId] = incomingForm
        }
      }
      for (attId, incomingAtt) in item.manifest.attachments {
        mergedAttachments[attId] = incomingAtt
      }
      for (themeId, incomingTheme) in item.manifest.themes {
        mergedThemes[themeId] = incomingTheme
      }
      for (key, entries) in item.manifest.dialogue {
        mergedDialogue[key] = entries
      }
      for (key, file) in item.manifest.audioFiles {
        mergedAudio[key] = file
        mergedAudioOwners[key] = owner
      }
      if let graph = item.manifest.progression {
        mergedProgression = graph
      }
      if let policy = item.manifest.defaultPolicy {
        mergedPolicy = policy
      }
    }

    baseForms = mergedForms
    refreshEffectiveForms()
    self.attachments = mergedAttachments
    self.themes = mergedThemes
    self.dialogueCatalog = mergedDialogue
    self.audioFiles = mergedAudio
    self.audioOwners = mergedAudioOwners
    self.progressionGraph = mergedProgression
    self.defaultPolicy = mergedPolicy
    self.validationIssues = allIssues
    refreshCatalog()
  }

  private var catalogPacks: [(owner: String?, pack: RegisteredPack)] = []

  private func refreshCatalog() {
    guard let source = catalogPacks.first(where: {
      $0.pack.directoryBacked && $0.pack.layer == .builtIn && $0.pack.manifest.packId == "builtin.default_naiwa"
    })?.pack, let builtin = source.rootDirectory, let form = source.manifest.forms["adult_naiwa"] else {
      catalog = nil
      return
    }
    do {
      guard let base = try CatalogLoader.readLayer(at: builtin, layer: .builtIn, owner: "builtin.default_naiwa",
                                                   verify: verifyBuiltinCatalog) else {
        throw CatalogError("No built-in catalog")
      }
      try CatalogValidator.validateBuiltin(base, form: form)
      var layers: [CatalogLayer] = []
      var issues: [String] = []
      var pluginIDs = Set<String>()
      var declaredRecipes: [String: PerformanceRecipe] = [:]
      for (module, pack) in catalogPacks {
        if pack.layer == .pluginOverlay {
          guard let module else { continue }
          pluginIDs.formUnion(pluginOwnedIntentIds(moduleId: module, forFormId: "adult_naiwa"))
          guard directoryBackedPluginIds.contains(module) else { continue }
        } else if !pack.directoryBacked {
          continue
        }
        if let form = pack.manifest.forms["adult_naiwa"] {
          let choice = outfitPreferences[form.formId] ?? form.defaultOutfitId
          let selected = choice.flatMap { form.outfits[$0] } ?? form
          declaredRecipes.merge(selected.intents) { _, new in new }
        }
        guard pack.layer != .builtIn else { continue }
        guard let directory = pack.rootDirectory else { continue }
        let owner = module ?? pack.manifest.packId
        do {
          if let layer = try CatalogLoader.readLayer(at: directory, layer: pack.layer, owner: owner) {
            layers.append(layer)
          }
        } catch {
          issues.append("Ignored \(owner): \(error)")
        }
      }
      // Validate declared media against their declaring packs. In-memory media substitutions
      // still go through live per-intent availability checks. Frame-indexed choreography must
      // additionally match the clip on the currently selected form, including in-memory clips.
      let live = forms["adult_naiwa"]?.intents ?? [:]
      let recipes = live.mapValues { recipe in
        recipe.intentId.hasPrefix("pose.") ? recipe : declaredRecipes[recipe.intentId] ?? recipe
      }
      var snapshot = CatalogMerger.merge(builtin: base, overlays: layers,
        recipes: recipes, audioKeys: Set(audioFiles.keys),
        activePlugins: Set(pluginPacks.keys), pluginRecipeIDs: pluginIDs)
      snapshot.pluginTitles = snapshot.pluginTitles.filter { pluginIDs.contains($0.key) }
      snapshot.diagnostics.append(contentsOf: issues)
      catalog = snapshot
    } catch {
      catalog = .safeDefault(String(describing: error))
    }
  }

  private static func mergeForm(base: FormManifest, override: FormManifest) -> FormManifest {
    var intents = base.intents
    for (k, v) in override.intents { intents[k] = v }

    var fallbacks = base.fallbackIntents
    for (k, v) in override.fallbackIntents { fallbacks[k] = v }

    var slots = base.attachmentSlots
    for (k, v) in override.attachmentSlots { slots[k] = v }

    var assetSlots = base.assetSlotOverrides
    for (assetKey, incomingMap) in override.assetSlotOverrides {
      var mergedMap = assetSlots[assetKey] ?? [:]
      for (slotId, spec) in incomingMap { mergedMap[slotId] = spec }
      assetSlots[assetKey] = mergedMap
    }

    var mergedRigs = base.poseRigs
    for (assetKey, rig) in override.poseRigs {
      mergedRigs[assetKey] = rig
    }

    var physics = base.physicsParams
    for (k, v) in override.physicsParams { physics[k] = v }

    var mergedTransitions = base.transitions
    for incoming in override.transitions {
      if let idx = mergedTransitions.firstIndex(where: {
        $0.fromIntent == incoming.fromIntent && $0.toIntent == incoming.toIntent
      }) {
        mergedTransitions[idx] = incoming
      } else {
        mergedTransitions.append(incoming)
      }
    }

    let mergedOverrides: FormVisualOverrides?
    if base.visualOverrides != nil || override.visualOverrides != nil {
      mergedOverrides = FormVisualOverrides(
        touchCursor: override.visualOverrides?.touchCursor ?? base.visualOverrides?.touchCursor,
        grabCursor: override.visualOverrides?.grabCursor ?? base.visualOverrides?.grabCursor,
        energyDropletAsset: override.visualOverrides?.energyDropletAsset ?? base.visualOverrides?.energyDropletAsset
      )
    } else {
      mergedOverrides = nil
    }

    var result = FormManifest(
      formId: override.formId,
      displayName: override.displayName.isEmpty ? base.displayName : override.displayName,
      capabilities: base.capabilities.union(override.capabilities),
      defaultIntentId: override.defaultIntentId.isEmpty ? base.defaultIntentId : override.defaultIntentId,
      attachmentSlots: slots,
      supportedSlots: base.supportedSlots.union(override.supportedSlots),
      assetSlotOverrides: assetSlots,
      poseRigs: mergedRigs,
      liveEyes: override.liveEyes ?? base.liveEyes,
      livingIdle: override.livingIdle ?? base.livingIdle,
      model3D: override.model3D ?? base.model3D,
      visualOverrides: mergedOverrides,
      intents: intents,
      transitions: mergedTransitions,
      fallbackIntents: fallbacks,
      physicsParams: physics
    )
    result.outfitId = override.outfitId ?? base.outfitId
    result.outfitName = override.outfitName ?? base.outfitName
    result.defaultOutfitId = override.defaultOutfitId ?? base.defaultOutfitId
    result.outfits = base.outfits.merging(override.outfits) { _, new in new }
    return result
  }

  /// Loads a structured JSON character pack directory:
  /// - `pack.json` (required metadata + optional inline maps)
  /// - `progression.json` (optional)
  /// - `dialogue.json` (optional)
  /// - `forms/*.json` (optional per-form manifests merged into `pack.forms`)
  public static func loadManifestFromDirectory(_ dir: URL) throws -> CharacterPackManifest? {
    let fm = FileManager.default
    func child(_ path: String) throws -> URL? {
      guard fm.fileExists(atPath: dir.appendingPathComponent(path).path) else { return nil }
      guard let safeURL = PackPathSecurity.resolveSafeURL(relativePath: path, inside: dir) else {
        throw CocoaError(.fileReadNoPermission)
      }
      return safeURL
    }

    func data(from file: URL) throws -> Data {
      guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
        throw CocoaError(.fileReadCorruptFile)
      }
      return try Data(contentsOf: file)
    }

    func jsonFiles(in subdirectory: String) throws -> [URL] {
      guard let directory = try child(subdirectory) else { return [] }
      let entries = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      return try entries.filter { $0.pathExtension == "json" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
        .compactMap { try child("\(subdirectory)/\($0.lastPathComponent)") }
    }

    guard let packFile = try child("pack.json") else { return nil }

    let decoder = JSONDecoder()
    let base = try decoder.decode(CharacterPackManifest.self, from: data(from: packFile))

    var forms = base.forms
    for file in try jsonFiles(in: "forms") {
      let form = try decoder.decode(FormManifest.self, from: data(from: file))
      forms[form.formId] = base.forms[form.formId].map { mergeForm(base: $0, override: form) } ?? form
    }

    for file in try jsonFiles(in: "outfits") {
      let variant = try decoder.decode(FormManifest.self, from: data(from: file))
      guard let id = variant.outfitId, !id.isEmpty, variant.outfitName?.isEmpty == false,
            let parent = forms[variant.formId], parent.outfitId != id, parent.outfits[id] == nil else { throw CocoaError(.fileReadCorruptFile) }
      forms[variant.formId]?.outfits[id] = variant
    }

    var themes = base.themes
    for file in try jsonFiles(in: "themes") {
      let theme = try decoder.decode(UIThemeManifest.self, from: data(from: file))
      themes[theme.themeId] = theme
    }

    var dialogue = base.dialogue
    if let dialogueFile = try child("dialogue.json") {
      let extra = try decoder.decode([String: [DialogueEntry]].self, from: data(from: dialogueFile))
      for (k, v) in extra { dialogue[k] = v }
    }

    var attachments = base.attachments
    if let attachmentsFile = try child("attachments.json") {
      let extra = try decoder.decode([String: AttachmentItemSpec].self, from: data(from: attachmentsFile))
      for (k, v) in extra { attachments[k] = v }
    }

    var progression = base.progression
    if let progFile = try child("progression.json") {
      progression = try decoder.decode(ProgressionGraph.self, from: data(from: progFile))
    }

    return CharacterPackManifest(
      schemaVersion: base.schemaVersion,
      packId: base.packId,
      displayName: base.displayName,
      forms: forms,
      attachments: attachments,
      themes: themes,
      dialogue: dialogue,
      audioFiles: base.audioFiles,
      progression: progression,
      defaultPolicy: base.defaultPolicy
    )
  }
}
