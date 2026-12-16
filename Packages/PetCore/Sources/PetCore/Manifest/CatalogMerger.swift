import Foundation

public enum CatalogMerger {
  /// Rebuild from source layers, never from a last-good merged snapshot. Plugin membership
  /// comes from the live registry, not from the configuration being restored.
  public static func merge(
    builtin: CatalogLayer, overlays: [CatalogLayer] = [], recipes: [String: PerformanceRecipe],
    audioKeys: Set<String>, activePlugins: Set<String> = [], pluginRecipeIDs: Set<String> = []
  ) -> DeclarativeCatalog {
    guard builtin.layer == .builtIn, let doc = builtin.intents, builtin.poses != nil,
          let theater = builtin.theater else { return .safeDefault("Incomplete built-in catalog") }

    let eligible = overlays.filter {
      $0.layer != .builtIn && ($0.layer != .pluginOverlay || activePlugins.contains($0.owner))
    }.sorted { lhs, rhs in
      // Plugin ties use module ID, like PackRegistry. Other ties retain registration order.
      if lhs.layer == .pluginOverlay && rhs.layer == .pluginOverlay { return lhs.owner < rhs.owner }
      return lhs.layer < rhs.layer
    }
    var diagnostics: [String] = []
    func build(_ layers: [CatalogLayer]) throws -> DeclarativeCatalog {
      var result = DeclarativeCatalog(
        intents: [], reservedPose: doc.reservedPose, pluginTitles: doc.pluginTitles ?? [:],
        pokeCounterIntents: doc.pokeCounterIntents ?? [], choreographies: [:], routines: [:],
        thinking: theater, independentAI: doc.independentAI ?? [], directChatExtras: doc.directChatExtras ?? [],
        diagnostics: diagnostics, isFallback: false)
      var blocked = pluginRecipeIDs
      for layer in [builtin] + layers {
        let plugin = layer.layer == .pluginOverlay
        func cap(_ proposed: Int, _ id: String) -> Int {
          let bounded = max(plugin || pluginRecipeIDs.contains(id) ? 3 : 1, proposed)
          if proposed != bounded { result.diagnostics.append("\(layer.owner): capped \(id) P\(proposed) to P\(bounded)") }
          return bounded
        }
        if let document = layer.intents {
          for var item in document.intents {
            let key = item.intentId
            item.priorityCap = cap(item.priorityCap, key)
            if plugin { blocked.insert(key) }
            if let index = result.intents.firstIndex(where: { $0.intentId == key }) {
              result.intents[index] = item
            } else {
              result.intents.append(item)
            }
          }
          if layer.layer != .builtIn {
            // Untrusted lists can never grant actions. Only explicit non-plugin policy may
            // further restrict the built-in selection, separately for each AI channel.
            if let requested = document.independentAI {
              if !plugin { result.independentAI.removeAll { $0 != "idle.front" && !requested.contains($0) } }
              if !Set(requested).isSubset(of: result.independentAI) {
                result.diagnostics.append("\(layer.owner): denied independent AI grants")
              }
            }
            if let requested = document.directChatExtras {
              if !plugin { result.directChatExtras.removeAll { !requested.contains($0) } }
              if !Set(requested).isSubset(of: result.directChatExtras) {
                result.diagnostics.append("\(layer.owner): denied direct chat grants")
              }
            }
            if let counters = document.pokeCounterIntents { result.pokeCounterIntents = counters }
          }
        }
        for var pose in layer.poses?.choreographies ?? [] {
          pose.priorityCap = cap(pose.priorityCap, pose.intentId)
          if plugin { blocked.insert(pose.intentId) }
          result.choreographies[pose.intentId] = pose
        }
        for routine in layer.poses?.routines ?? [] { result.routines[routine.actionId] = routine }
        if let thinking = layer.theater { result.thinking = thinking }
      }
      // These compile-time upper bounds live with the model parser, never in a pack.
      let autonomous = NaiwaBrainActionWhitelist.allowedSet.subtracting(blocked)
      let chat = Set(NaiwaBrainActionWhitelist.directChatExtraActionIds).subtracting(blocked)
      let denied = result.independentAI.filter { !autonomous.contains($0) }
        + result.directChatExtras.filter { !chat.contains($0) }
      if !denied.isEmpty { result.diagnostics.append("Denied AI actions: \(denied.joined(separator: ", "))") }
      result.independentAI.removeAll { !autonomous.contains($0) }
      result.directChatExtras.removeAll { !chat.contains($0) }
      try CatalogValidator.validate(result, recipes: recipes, audioKeys: audioKeys)
      return result
    }

    // Validate once after all overrides. If the transaction fails, retry progressively lower
    // prefixes of *this* active layer list. A higher layer may legitimately repair a lower one.
    var candidates = eligible
    while true {
      do { return try build(candidates) }
      catch {
        guard let dropped = candidates.popLast() else {
          return .safeDefault((diagnostics + ["\(builtin.owner): \(error)"]).joined(separator: " / "))
        }
        diagnostics.append("Rolled back \(dropped.owner): \(error)")
      }
    }
  }
}
