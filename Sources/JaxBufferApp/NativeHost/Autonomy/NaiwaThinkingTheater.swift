import Cocoa
import Foundation
import Observation
import PetCore
import SettingsDomain

public struct NaiwaThinkingBeat: Equatable, Sendable {
  public let text: String
  public let mood: PetThoughtMood

  public init(text: String, mood: PetThoughtMood) {
    self.text = text
    self.mood = mood
  }
}

/// Owns the thought sequence and timing overrides. Each conversation samples one merged theater.
@MainActor
@Observable
public final class NaiwaThinkingTheater {
  private unowned let facade: PetAutonomyController

  init(facade: PetAutonomyController) { self.facade = facade }

  public nonisolated static func makeBeatSequence(for userMessage: String, seed: Int) -> [NaiwaThinkingBeat] {
    sequence(for: userMessage, seed: seed, theater: AssetRootLocator.defaultCatalog.thinking)
  }

  nonisolated static func sequence(for message: String, seed: Int, theater: ThinkingTheater) -> [NaiwaThinkingBeat] {
    theater.beats(for: message, seed: seed).map {
      NaiwaThinkingBeat(text: $0.text, mood: PetThoughtMood(rawValue: $0.mood.rawValue) ?? .thinking)
    }
  }

  private(set) var chatThinkingStartedAt: Date?
  private(set) var isBrainThinking: Bool = false
  func setThinking(_ active: Bool) { isBrainThinking = active }
  private(set) var pendingUserChatMessage: String? = nil
  private(set) var activeThinkingThought: String? = nil
  private var minimumThinkingOverride: TimeInterval? =
    ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ? 0 : nil
  private var beatStepOverride: TimeInterval?
  /// Minimum organic reaction beat (seconds) so ultra-fast/offline replies still bloom a lively
  /// thinking cloud + pondering posture before speaking. Automatically `0` in XCTest / diagnostics.
  var minimumChatThinkingSeconds: TimeInterval {
    get { minimumThinkingOverride ?? facade.catalog.thinking.minimumSeconds }
    set { minimumThinkingOverride = newValue }
  }
  /// Calm reading interval between rolling inner-thought beats while awaiting a slow remote model.
  var thinkingBeatStepSeconds: TimeInterval {
    get { beatStepOverride ?? facade.catalog.thinking.stepSeconds }
    set { beatStepOverride = newValue }
  }
  private var thinkingBeatSequenceCursor: Int = 0

  /// Direct 2A quiet chat with INFP Naiwa — opens with an instant tactile perk + rolling
  /// INFP inner-thought cloud (`• ○ ☁`), runs model-agnostic slow brain (or authentic offline
  /// INFP fallback), then lands into a curved speech bubble + Zero-Gate-verified 60fps action.
  @discardableResult
  func sendChatMessageToNaiwa(_ text: String) async -> BrainChatOutcome? {
    let owner = facade
    defer { withExtendedLifetime(owner) {} }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !isBrainThinking else { return nil }
    if !facade.floatingStage.isActive {
      facade.floatingStage.setActive(true)
    }

    if let reply = facade.handleNaturalCommand?(trimmed) {
      facade.slowBrainSlot.recordLocalChatExchange(userMessage: trimmed, reply: reply)
      facade.refreshChatHistory()
      if !facade.interaction.isLiftedNow && !facade.locomotion.isFallingFromPickup {
        facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
      }
      NativeAudioPlayer.shared.playFoley(.qbeSelect)
      facade.floatingStage.showPrimaryBubble(reply, duration: 4.5)
      return BrainChatOutcome(
        suggestion: SlowBrainSuggestion(preferredActionId: nil, bubbleText: reply, rationale: "本地提醒"),
        usedRemoteModel: false
      )
    }

    let nowMs = CoreClock.nowMs()
    let ctx = facade.behavior.buildCognitionContext(nowMs: nowMs)

    // 1. Instant 0ms tactile feedback: optimistic user turn + attentive pondering posture + Beat-0 thinking cloud!
    thinkingBeatSequenceCursor &+= 1
    let theater = facade.catalog.thinking
    let beats = NaiwaThinkingTheater.sequence(for: trimmed, seed: thinkingBeatSequenceCursor, theater: theater)
    let firstBeat = beats[0]

    isBrainThinking = true
    chatThinkingStartedAt = Date()
    pendingUserChatMessage = trimmed
    activeThinkingThought = firstBeat.text

    // If strolling around when the user talks to her, halt cleanly so she turns to listen & ponder instead of walking off!
    if facade.currentPrimaryIntent == "walk.normal" || facade.currentPrimaryIntent == "walk.strut" || facade.currentPrimaryIntent == "run.sprint" {
      _ = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "idle.front", source: .directChat, reason: "停步倾听"))
      facade.behavior.setBehavior(nil, seconds: 0)
    }
    facade.floatingStage.setPrimaryThinkingActive(true)

    if !facade.interaction.isLiftedNow && !facade.locomotion.isFallingFromPickup {
      facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.26)
    }
    NativeAudioPlayer.shared.playFoley(.qbeBead, volumeMultiplier: 0.68)
    facade.floatingStage.showPrimaryThought(firstBeat.text, mood: firstBeat.mood, duration: theater.initialDuration)

    // 2. Calm rolling multi-beat brain theater while waiting on slower remote LLMs (in-place morph, zero blink!)
    let stepSeconds = max(0.25, thinkingBeatStepSeconds)
    let rollingTask = Task { @MainActor [weak self] in
      guard beats.count > 1 else { return }
      for beat in beats.dropFirst() {
        try? await Task.sleep(for: .milliseconds(Int(stepSeconds * 1000)))
        guard !Task.isCancelled, let self, self.isBrainThinking else { return }
        self.activeThinkingThought = beat.text
        self.facade.floatingStage.morphPrimaryThought(beat.text, mood: beat.mood, duration: theater.rollingDuration)
        if !self.facade.interaction.isLiftedNow && !self.facade.locomotion.isFallingFromPickup {
          self.facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.16)
        }
        NativeAudioPlayer.shared.playFoley(.qbeBead, volumeMultiplier: 0.34)
      }
    }

    let startedAt = CACurrentMediaTime()
    let outcome = await facade.slowBrainSlot.converse(userMessage: trimmed, context: ctx)

    // Give offline / ultra-fast models a crisp natural reaction beat so the thinking cloud + pondering posture
    // actually breathe before replying rather than teleporting mechanically at 0ms.
    let minBeat = max(0.0, minimumChatThinkingSeconds)
    if minBeat > 0.01 {
      let elapsed = CACurrentMediaTime() - startedAt
      let remaining = minBeat - elapsed
      if remaining > 0.04 {
        try? await Task.sleep(for: .milliseconds(Int(remaining * 1000)))
      }
    }

    rollingTask.cancel()
    facade.floatingStage.setPrimaryThinkingActive(false)
    isBrainThinking = false
    chatThinkingStartedAt = nil
    pendingUserChatMessage = nil
    activeThinkingThought = nil
    facade.refreshChatHistory()
    facade.refreshBrainStatus()

    // 3. Reply landing feel: crisp confirmation bead + expressive micro-bounce + curved speech bubble!
    NativeAudioPlayer.shared.playFoley(.qbeSelect, volumeMultiplier: 0.60)
    if !facade.interaction.isLiftedNow && !facade.locomotion.isFallingFromPickup {
      facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
    }

    facade.behavior.applySlowBrainSuggestion(
      outcome.suggestion,
      source: outcome.usedRemoteModel ? "INFP慢脑对话" : "离线快脑对话",
      isDirectChat: true,
      userPromptPreview: trimmed,
      nowMs: CoreClock.nowMs()
    )
    if (outcome.suggestion.bubbleText ?? "").isEmpty && (outcome.suggestion.innerMonologue ?? "").isEmpty {
      facade.floatingStage.dismissPrimaryBubble()
    }
    return outcome
  }
}
