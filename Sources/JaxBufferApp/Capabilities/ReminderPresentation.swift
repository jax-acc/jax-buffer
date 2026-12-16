import Cocoa
import PetCore

extension PetSchedulerService {
  public static let reminderDueGentleSignalKind = "schedule.reminder.due.gentle"
  public static let reminderDueStrictSignalKind = "schedule.reminder.due.strict"

  static func dueSignalKey(for rule: ScheduledRule) -> String { "reminder:\(rule.id)" }

  static func dueSignalKind(strict: Bool) -> String {
    strict ? reminderDueStrictSignalKind : reminderDueGentleSignalKind
  }
}

extension PerformanceBubbleCue {
  @MainActor static let defaultHolding = PerformanceBubbleCue(
    intent: BasicDanceCatalog.water, owner: "action.offer_water.holding", frame: 180,
    dialogueKey: "reminder.water.holding", fallbackLines: [
      "快喝一口吧…这杯子比我还沉…",
      "我很淡定，真的，只是脚有点稳不住…",
      "水都快晃出来了，先抿一口嘛…",
      "再不接过去，我胳膊要酸啦…",
      "盯——半小时了，该补水了哦…",
      "这杯满的，帮我喝掉一点吧…",
    ])
}

extension PetAutonomyController {
  func reminderArbitrationSnapshot() -> ReminderArbitrationSnapshot {
    let activity = activitySnapshot()
    var state = ReminderArbitrationSnapshot()
    state.currentIntent = activity.currentIntent
    state.isMidairLocked = activity.isMidairLocked
    state.isTransitionLocked = activity.isTransitionLocked
    state.isInteractingOrThinking = activity.isInteractingOrThinking
    state.activeInteractionDurationSec = activity.activeInteractionDurationSec
    state.isUserTriggeredPerformance = activity.isUserTriggeredPerformance
    state.isFullscreenOrMeeting = activity.isFullscreenOrMeeting
    state.isGamingApp = activity.isGamingApp
    return state
  }

  func exitPerformanceForReminder() {
    transitions.exitScheduledPerformance()
  }

  func playReminderCompletion(_ intent: String) {
    transitions.queueScheduledCompletion(intent, source: "完成提醒", hold: intent == "dance.hip" ? 5 : 3, ttl: 20)
  }

  typealias ReminderDancePlayback = PetTransitionCoordinator.ScheduledPlayback

  func startReminderDance(_ intent: String, owner: UUID? = nil) -> ReminderDancePlayback? {
    transitions.startScheduledPerformance(intent, owner: owner, reason: "提醒舞蹈",
      policy: .init(actionSource: .reminderPerformance, priorityCap: .p3Autonomous,
                    protectionOwner: .reminderPerformance))
  }

  func isPlayingReminderDance(_ playback: ReminderDancePlayback) -> Bool {
    transitions.isPlayingScheduledPerformance(playback)
  }

  func cancelReminderDance(_ playback: ReminderDancePlayback) {
    transitions.cancelScheduledPerformance(playback)
  }

  func clearReminderCompletion() {
    transitions.clearScheduledCompletion()
  }

  var shouldLeapForReminder: Bool { locomotion.shouldLeapToFocus }

  func leapForReminder(isProtected: () -> Bool) async {
    await locomotion.leapToFocus(source: "定时提醒", title: "留在提醒位置", isProtected: isProtected)
  }
}

extension LayeredPetView {
  public func triggerReminderRipple(isStrict: Bool) { emitParticles(.attentionRipple(emphasized: isStrict)) }
}

extension DesktopFloatingStageAdapter {
  public func triggerReminderRipple(isStrict: Bool) { emitParticles(.attentionRipple(emphasized: isStrict)) }
}
