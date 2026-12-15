import Foundation

public enum DomainEventType {
  public static let metricAdd = "metric.add"
  public static let metricSet = "metric.set"
  public static let formUnlock = "form.unlock"
  public static let formActivate = "form.activate"
  public static let appearanceSelect = "appearance.select"
  public static let flagSet = "flag.set"
  public static let flagClear = "flag.clear"
  public static let inventoryDelta = "inventory.delta"
  public static let attachmentEquip = "attachment.equip"
  public static let attachmentUnequip = "attachment.unequip"
  public static let peerInteraction = "peer.interaction"
}

/// Immutable, idempotent domain mutation event supporting local replay and future sync.
public struct DomainEvent: Sendable, Codable, Equatable {
  public let eventId: UUID
  public let type: String
  public let source: SignalSource
  public let payload: [String: JSONValue]
  public let timestampMs: Int64

  public init(
    eventId: UUID = UUID(),
    type: String,
    source: SignalSource = .localSystem,
    payload: [String: JSONValue] = [:],
    timestampMs: Int64 = CoreClock.nowMs()
  ) {
    self.eventId = eventId
    self.type = type
    self.source = source
    self.payload = payload
    self.timestampMs = timestampMs
  }
}

public enum PetProfileReducer {
  /// Pure deterministic reducer applying one domain event to a profile snapshot.
  public static func reduce(_ profile: inout PetProfile, event: DomainEvent) {
    profile.lastSeenAtMs = max(profile.lastSeenAtMs, event.timestampMs)

    switch event.type {
    case DomainEventType.metricAdd:
      guard let key = event.payload["key"]?.stringValue,
            let delta = event.payload["delta"]?.doubleValue else { return }
      profile.metrics[key, default: 0] += delta

    case DomainEventType.metricSet:
      guard let key = event.payload["key"]?.stringValue,
            let value = event.payload["value"]?.doubleValue else { return }
      profile.metrics[key] = value

    case DomainEventType.formUnlock:
      guard let formId = event.payload["formId"]?.stringValue, !formId.isEmpty else { return }
      let unlocked = profile.unlockedFormIds.insert(formId).inserted
      if profile.activeFormId == formId { profile.growthFormBeforePreview = nil }
      if event.payload["activate"]?.boolValue == true {
        profile.activeFormId = formId
        profile.growthFormBeforePreview = nil
      }
      if unlocked, let equipment = event.payload["unlockEquipment"]?.objectValue {
        for (slot, value) in equipment {
          guard let item = value.stringValue, !item.isEmpty else { continue }
          profile.inventory[item] = max(1, profile.inventory[item] ?? 0)
          if profile.activeFormId == formId && profile.equippedAttachments[slot] == nil {
            profile.equippedAttachments[slot] = item
          }
        }
      }

    case DomainEventType.appearanceSelect:
      guard let formId = event.payload["formId"]?.stringValue else { return }
      profile.growthFormBeforePreview = profile.unlockedFormIds.contains(formId) ? nil : (profile.growthFormBeforePreview ?? profile.activeFormId)
      profile.activeFormId = formId
      if let outfit = event.payload["outfitId"]?.stringValue {
        var choices = profile.selectedOutfits ?? [:]
        choices[formId] = outfit
        profile.selectedOutfits = choices
      }

    case DomainEventType.formActivate:
      guard let formId = event.payload["formId"]?.stringValue, !formId.isEmpty else { return }
      if profile.unlockedFormIds.contains(formId) || event.payload["force"]?.boolValue == true {
        profile.unlockedFormIds.insert(formId)
        profile.activeFormId = formId
        profile.growthFormBeforePreview = nil
      }

    case DomainEventType.flagSet:
      guard let key = event.payload["key"]?.stringValue, !key.isEmpty else { return }
      profile.flags.insert(key)

    case DomainEventType.flagClear:
      guard let key = event.payload["key"]?.stringValue else { return }
      profile.flags.remove(key)

    case DomainEventType.inventoryDelta:
      guard let itemId = event.payload["itemId"]?.stringValue,
            let delta = event.payload["delta"]?.intValue else { return }
      let next = max(0, (profile.inventory[itemId] ?? 0) + delta)
      if next == 0 {
        profile.inventory.removeValue(forKey: itemId)
      } else {
        profile.inventory[itemId] = next
      }

    case DomainEventType.attachmentEquip:
      guard let slot = event.payload["slot"]?.stringValue,
            let attachmentId = event.payload["attachmentId"]?.stringValue else { return }
      profile.equippedAttachments[slot] = attachmentId

    case DomainEventType.attachmentUnequip:
      guard let slot = event.payload["slot"]?.stringValue else { return }
      profile.equippedAttachments.removeValue(forKey: slot)

    case DomainEventType.peerInteraction:
      guard let peerId = event.payload["peerId"]?.stringValue, !peerId.isEmpty else { return }
      let name = event.payload["displayName"]?.stringValue ?? peerId
      let formId = event.payload["formId"]?.stringValue
      var existing = profile.relationships[peerId] ?? PeerRecord(
        peerId: peerId,
        displayName: name,
        lastKnownFormId: formId,
        interactionCount: 0,
        lastInteractionAtMs: event.timestampMs
      )
      existing.displayName = name
      if let formId { existing.lastKnownFormId = formId }
      existing.interactionCount += 1
      existing.lastInteractionAtMs = max(existing.lastInteractionAtMs, event.timestampMs)
      profile.relationships[peerId] = existing

    default:
      break
    }
  }
}
