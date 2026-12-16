import Foundation

enum CatalogValidator {
  private static func check(_ valid: Bool, _ field: String) throws {
    if !valid { throw CatalogError("Invalid \(field)") }
  }

  private static func text(_ value: String) -> Bool {
    (1...512).contains(value.unicodeScalars.count) && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !value.unicodeScalars.contains { $0.value < 32 }
  }

  private static func pool(_ values: [String]) -> Bool {
    (1...128).contains(values.count) && values.allSatisfy(text)
  }

  private static func id(_ value: String) -> Bool {
    value.utf8.count <= 128 && value.range(of: #"^[a-z][a-z0-9_]*(\.[a-z0-9_]+)+\z"#, options: .regularExpression) != nil
  }

  private static func uniqueIDs(_ ids: [String]) -> Bool {
    ids.count <= 128 && Set(ids).count == ids.count && ids.allSatisfy(id)
  }

  static func validateBuiltin(_ layer: CatalogLayer, form: FormManifest) throws {
    let items = layer.intents?.intents ?? []
    try check(form.formId == "adult_naiwa" && Set(items.map(\.intentId)) == Set(form.intents.keys),
              "intent_catalog.json built-in recipe coverage")
    for item in items {
      try check(item.clipAsset == form.intents[item.intentId]?.clipAsset,
                "intent_catalog.json \(item.intentId) clipAsset")
    }
  }

  static func validateLayer(_ layer: CatalogLayer) throws {
    let builtin = layer.layer == .builtIn
    if let doc = layer.intents {
      try check(doc.schemaVersion == 1 && uniqueIDs(doc.intents.map(\.intentId)), "intent_catalog.json version/IDs")
      for list in [doc.independentAI, doc.directChatExtras, doc.pokeCounterIntents].compactMap({ $0 }) {
        try check(uniqueIDs(list), "intent_catalog.json list")
      }
      if builtin {
        try check(doc.independentAI?.contains("idle.front") == true && doc.directChatExtras?.isEmpty == false
                    && doc.pokeCounterIntents?.isEmpty == false && doc.pluginTitles != nil && doc.reservedPose != nil,
                  "intent_catalog.json required lists")
      }
      if let slot = doc.reservedPose {
        try check(slot.intentId == "pose.typing_work" && [slot.title, slot.menuTitle, slot.tooltip].allSatisfy(text),
                  "reservedPose")
      }
      for (key, value) in doc.pluginTitles ?? [:] {
        try check(key.hasPrefix("plugin.") && id(key) && text(value), "pluginTitles")
      }
      for item in doc.intents {
        try check(text(item.title) && (0...3).contains(item.priorityCap)
                    && item.tooltip.map(text) != false, "\(item.intentId) metadata")
        if let clip = item.clipAsset {
          try check(clip.hasPrefix("clips/") && clip.hasSuffix(".webp") && PackPathSecurity.isSafeRelativePath(clip),
                    "\(item.intentId) clipAsset")
        }
      }
    }
    if let doc = layer.poses {
      try check(doc.schemaVersion == 1 && uniqueIDs(doc.choreographies.map(\.intentId))
                  && uniqueIDs((doc.routines ?? []).map(\.actionId)), "choreographies.json version/IDs")
      if builtin {
        try check(doc.choreographies.count == 12 && doc.routines?.count == 3, "choreographies.json required poses/routines")
      }
      for pose in doc.choreographies {
        try check((0...3).contains(pose.priorityCap) && pool(pose.openingLines) && pose.pokeLine.map(text) != false,
                  "\(pose.intentId) lines/priorityCap")
        if let preludes = pose.preludes {
          try check((1...128).contains(preludes.count) && preludes.last?.sourceContains == nil, "\(pose.intentId) default prelude")
          for p in preludes {
            try check(text(p.text) && p.sourceContains.map(pool) != false && (p.bubbleStyle == .thought) == (p.mood != nil),
                      "\(pose.intentId) prelude")
          }
        }
      }
    }
    if let t = layer.theater {
      try check(t.schemaVersion == 1 && (0...10).contains(t.minimumSeconds) && (0.25...60).contains(t.stepSeconds)
                  && (0.1...60).contains(t.initialDuration) && (0.1...60).contains(t.rollingDuration),
                "thinking_theater.json timing")
      try check((1...128).contains(t.groups.count) && pool(t.general.map(\.text)) && t.escalations.count == 3,
                "thinking_theater.json pools")
      for group in t.groups {
        try check(pool(group.keywords) && pool(group.lines) && (1...512).contains(group.maxCharacters ?? 1),
                  "thinking_theater.json keyword group")
      }
      for step in t.escalations {
        try check((1...1024).contains(step.divisor) && pool(step.beats.map(\.text)), "thinking_theater.json escalation")
      }
    }
  }

  /// Validate references against the final effective form AND the final catalog. A valid fragment
  /// may still invalidate inherited routines, pose frame spans, AI permissions or audio bindings.
  static func validate(_ catalog: DeclarativeCatalog, recipes: [String: PerformanceRecipe],
                       audioKeys: Set<String>) throws {
    let ids = Set(catalog.intents.map(\.intentId))
    let poses = Set(catalog.intents.filter(\.group.isPose).map(\.intentId))
    try check(ids.isSuperset(of: ["idle.front", "fidget.wink", "emotion.happy"])
                && catalog.independentAI.contains("idle.front") && !ids.contains("pose.typing_work"),
              "intent_catalog.json required interactions")
    try check(poses == Set(catalog.choreographies.keys), "pose/choreography coverage")
    try check(Set(catalog.independentAI + catalog.directChatExtras).isSubset(of: ids), "AI intent reference")
    for item in catalog.intents {
      let key = item.intentId
      guard let recipe = recipes[key], recipe.intentId == key, recipe.channels.contains(.pose) else {
        throw CatalogError("Missing pose recipe for \(key)")
      }
      try check((1...3).contains(item.priorityCap), "\(key) priorityCap")
      if let clip = item.clipAsset {
        try check(recipe.resolvedClipAssets == [clip], "\(key) clipAsset")
      }
      if item.group.isPose || item.group == .dance || item.group == .water {
        try check(!recipe.looping && recipe.frameRate == 60 && item.clipAsset != nil, "\(key) one-shot clip")
      }
      try check(item.group.isPose == key.hasPrefix("pose.") && (!item.group.isPose || item.tooltip != nil),
                "\(key) pose group")
      try check((item.group == .water) == (key == "action.offer_water")
                  && (item.group == .dance) == (item.audioSync?.mode == .audioClocked)
                  && item.audioSync?.audioKey == recipe.audioKey, "\(key) audio contract")
      if let sync = item.audioSync {
        try check(sync.audioKey == key && audioKeys.contains(key) && recipe.frameRate == 60, "\(key) audioKey")
        switch sync.mode {
        case .audioClocked:
          try check(key.hasPrefix("dance.") && sync.sampleRate == 48_000 && sync.samplesPerFrame == 800, "\(key) ALAC")
        case .accompaniment:
          try check(sync.sampleRate == 44_100 && sync.samplesPerFrame == nil, "\(key) AAC")
        }
      }
    }
    for id in poses.sorted() {
      guard let pose = catalog.choreographies[id], let frameCount = recipes[id]?.clipFrameCount else {
        throw CatalogError("Missing frame count for \(id)")
      }
      try check(pose.stages.map(\.id) == ["entry", "peak", "exit"] && (1...3).contains(pose.priorityCap),
                "\(id) stages/priorityCap")
      var start = 0
      for stage in pose.stages {
        try check(stage.startFrame == start && stage.endFrame >= start && stage.endFrame < frameCount && stage.endFrame < 1_000_000,
                  "\(id).\(stage.id) frame span")
        start = stage.endFrame + 1
        try check((0.25...4).contains(stage.speedMultiplier) && (0...10).contains(stage.holdAtEndSeconds)
                    && (stage.id != "peak" || stage.holdAtEndSeconds > 0)
                    && (0.1...30).contains(stage.bubbleDuration) && (0...1).contains(stage.jellyImpulse),
                  "\(id).\(stage.id) timing/impulse")
        try check(pool(stage.lines) && (stage.bubbleStyle == .thought) == (stage.mood != nil),
                  "\(id).\(stage.id) lines/mood")
      }
      try check(start == frameCount, "\(id) incomplete clip")
    }
    for key in catalog.pokeCounterIntents {
      try check(catalog.choreographies[key]?.pokeLine != nil, "\(key) poke counter")
    }
    for key in catalog.routines.keys.sorted() {
      guard let routine = catalog.routines[key] else { continue }
      try check(!routine.pool.isEmpty && uniqueIDs(routine.pool) && poses.isSuperset(of: routine.pool)
                  && routine.followUps.count <= 128, "\(key) pool")
      for next in routine.followUps {
        try check((next.fromIntent.map(routine.pool.contains) ?? true)
                    && (poses.contains(next.intentId) || next.intentId == "sleep.prone" && ids.contains(next.intentId))
                    && next.fromIntent != next.intentId
                    && routine.pool.contains(where: { $0 != next.intentId }) && text(next.source), "\(key) follow-up reference")
        try check([next.minEnergy, next.maxEnergy, next.minMood].compactMap { $0 }.allSatisfy { (0...100).contains($0) }
                    && (next.minEnergy ?? 0) <= (next.maxEnergy ?? 100), "\(key) thresholds")
      }
    }
  }
}
