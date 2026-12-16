import Foundation

/// The order of intents, routine pools, keywords and dialogue variants is part of the contract.
public struct CatalogIntent: Codable, Sendable, Equatable {
  public enum Group: String, Codable, Sendable {
    case other, dance, water, chinRest, martial, tsundere
    public var isPose: Bool { self == .chinRest || self == .martial || self == .tsundere }
  }

  public struct AudioSync: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable { case audioClocked, accompaniment }
    public let mode: Mode
    public let audioKey: String
    public let sampleRate: Int
    public let samplesPerFrame: Int?
  }

  public let intentId: String
  public let title: String
  public let group: Group
  public internal(set) var priorityCap: Int
  public let tooltip: String?
  public let clipAsset: String?
  public let audioSync: AudioSync?
}

/// Display metadata only. A reserved menu slot cannot authorize playback, AI or a follow-up.
public struct ReservedPose: Codable, Sendable, Equatable {
  public let intentId, title, menuTitle, tooltip: String
}

public enum CatalogMood: String, Codable, Sendable {
  case daydream, thinking, coding, music, cozy, laugh, hungry, curious
}

public struct PoseChoreography: Codable, Sendable, Equatable {
  public enum Bubble: String, Codable, Sendable { case thought, speech, spark }
  public enum Foley: String, Codable, Sendable { case poke, rubWarm, land, lift, qbeBead, qbeSelect, gasp }

  public struct Stage: Codable, Sendable, Equatable {
    public let id: String
    public let startFrame, endFrame: Int
    public let speedMultiplier, holdAtEndSeconds: Double
    public let lines: [String]
    public let bubbleStyle: Bubble
    public let mood: CatalogMood?
    public let bubbleDuration: Double
    public let foleyCue: Foley?
    public let jellyImpulse: Double
  }

  public struct Prelude: Codable, Sendable, Equatable {
    public let text: String
    public let bubbleStyle: Bubble
    public let mood: CatalogMood?
    public let sourceContains: [String]?
  }

  public let intentId: String
  public internal(set) var priorityCap: Int
  public let openingLines: [String]
  public let pokeLine: String?
  public let preludes: [Prelude]?
  public let stages: [Stage]

  public func prelude(for source: String) -> Prelude? {
    preludes?.first { line in line.sourceContains?.contains(where: source.contains) ?? true }
  }
}

public struct PoseRoutine: Codable, Sendable, Equatable {
  public struct FollowUp: Codable, Sendable, Equatable {
    public let fromIntent: String?
    public let intentId, source: String
    public let minEnergy, maxEnergy, minMood: Int?
    public let requiresNoWindow: Bool?
  }

  public let actionId: String
  public let pool: [String]
  public let followUps: [FollowUp]

  public func followUp(after intent: String, energy: Double, mood: Double, hasWindow: Bool) -> FollowUp? {
    followUps.first {
      $0.intentId != intent && ($0.fromIntent == nil || $0.fromIntent == intent)
        && energy >= Double($0.minEnergy ?? 0) && energy <= Double($0.maxEnergy ?? 100)
        && mood >= Double($0.minMood ?? 0) && ($0.requiresNoWindow != true || !hasWindow)
    }
  }
}

public struct ThinkingTheater: Codable, Sendable, Equatable {
  public struct Beat: Codable, Sendable, Equatable {
    public let text: String
    public let mood: CatalogMood
  }

  struct Group: Codable, Sendable, Equatable {
    let keywords, lines: [String]
    let mood: CatalogMood
    let maxCharacters: Int?
  }

  struct Escalation: Codable, Sendable, Equatable {
    let divisor: Int
    let beats: [Beat]
  }

  let schemaVersion: Int
  public let minimumSeconds, stepSeconds, initialDuration, rollingDuration: Double
  let groups: [Group]
  let general: [Beat]
  let escalations: [Escalation]

  /// Signed 64-bit wrapping hash over Unicode scalars, followed by unsigned magnitude.
  /// Avoid abs(Int.min) and process-randomized hashValue on every platform.
  public func beats(for message: String, seed: Int) -> [Beat] {
    // Also keep directly decoded (untrusted) values safe before they reach a merger.
    guard !general.isEmpty, groups.allSatisfy({ !$0.lines.isEmpty }),
          escalations.allSatisfy({ $0.divisor > 0 && !$0.beats.isEmpty }) else { return Self.safe.general }
    let lower = message.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let hash = lower.unicodeScalars.reduce(Int64(0)) { ($0 &* 31) &+ Int64($1.value) }
    let s = (hash &+ Int64(seed)).magnitude
    func pick<T>(_ pool: [T], divisor: Int = 1) -> T {
      pool[Int((s / UInt64(divisor)) % UInt64(pool.count))]
    }
    let group = groups.first { group in
      (group.maxCharacters.map { lower.count <= $0 } ?? true) && group.keywords.contains(where: lower.contains)
    }
    let first = group.map { Beat(text: pick($0.lines), mood: $0.mood) } ?? pick(general)
    return [first] + escalations.map { pick($0.beats, divisor: $0.divisor) }
  }

  static let safe = Self(schemaVersion: 1, minimumSeconds: 1.35, stepSeconds: 3.8,
                         initialDuration: 16, rollingDuration: 12, groups: [],
                         general: [Beat(text: "小脑瓜正在偷偷组织语言…", mood: .thinking)], escalations: [])
}

/// Only the merger constructs snapshots. No process-global mutable registry, or previous merged
/// snapshot, participates in a reload. A removed owner's data cannot be a rollback candidate.
public struct DeclarativeCatalog: Sendable {
  public internal(set) var intents: [CatalogIntent]
  public internal(set) var reservedPose: ReservedPose?
  /// Built-in translations, never a source of playable intents or permissions.
  public internal(set) var pluginTitles: [String: String]
  public internal(set) var pokeCounterIntents: [String]
  public internal(set) var choreographies: [String: PoseChoreography]
  public internal(set) var routines: [String: PoseRoutine]
  public internal(set) var thinking: ThinkingTheater
  public internal(set) var independentAI, directChatExtras: [String]
  public internal(set) var diagnostics: [String]
  public let isFallback: Bool

  public static func safeDefault(_ reason: String) -> Self {
    let basics = [("idle.front", "松弛待机"), ("fidget.wink", "得意眨眼"), ("emotion.happy", "开心微笑")]
    return Self(intents: basics.map {
      CatalogIntent(intentId: $0.0, title: $0.1, group: .other, priorityCap: 1,
                    tooltip: nil, clipAsset: nil, audioSync: nil)
    }, reservedPose: nil, pluginTitles: [:], pokeCounterIntents: [], choreographies: [:],
       routines: [:], thinking: .safe, independentAI: ["idle.front"], directChatExtras: [],
       diagnostics: ["Using safe catalog: " + reason], isFallback: true)
  }

  public func title(for id: String) -> String {
    if let reservedPose, reservedPose.intentId == id { return reservedPose.title }
    return intents.first { $0.intentId == id }?.title ?? pluginTitles[id] ?? id
  }

  /// Apply after alias resolution as well, so synonyms cannot restore a denied action.
  public func allowedAIAction(_ sanitized: String, directChat: Bool) -> String {
    independentAI.contains(sanitized) || (directChat && directChatExtras.contains(sanitized))
      ? sanitized : "idle.front"
  }

  /// Caps may only demote a request. Physical and focus locks originate exclusively in the kernel.
  public func priority(for id: String, source: PetStateWriteSource) -> PetActionPriority {
    guard source.defaultPriority != .p0PhysicalOrSafety else { return .p0PhysicalOrSafety }
    return max(source.defaultPriority, ceiling(for: id))
  }

  private func ceiling(for id: String) -> PetActionPriority {
    let limit = max(intents.first { $0.intentId == id }?.priorityCap ?? 1, choreographies[id]?.priorityCap ?? 1)
    return PetActionPriority(rawValue: limit) ?? .p3Autonomous
  }

  public func capped(_ request: PetStateTransitionRequest,
                     policy: PlaybackActionPolicy? = nil) -> PetStateTransitionRequest {
    guard request.source.defaultPriority != .p0PhysicalOrSafety else { return request }
    let cap = max(priority(for: request.targetIntent, source: request.source),
                  policy?.priorityCap ?? request.source.defaultPriority)
    guard request.priority < cap else { return request }
    return PetStateTransitionRequest(targetIntent: request.targetIntent, source: request.source,
      priority: cap, reason: request.reason, locksMidair: request.locksMidair,
      isNaturalCompletionReturn: request.isNaturalCompletionReturn, applyRefractoryLock: request.applyRefractoryLock,
      requestedHoldSeconds: request.requestedHoldSeconds)
  }
}
