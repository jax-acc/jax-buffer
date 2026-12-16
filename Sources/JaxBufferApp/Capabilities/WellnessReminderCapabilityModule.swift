import Cocoa
import Foundation
import Observation
import PetCore
import SettingsDomain
import SwiftUI

public enum ReminderCategoryKind: String, Sendable, Codable, Equatable {
  case water
  case stretch
  case eyes
  case custom

  var presentationIntent: String {
    switch self {
    case .water: "reminder.water"
    case .stretch: "reminder.stretch"
    case .eyes: "reminder.eyes"
    case .custom: "social.wave"
    }
  }
}

public struct ReminderRuleModel: Sendable, Codable, Identifiable, Equatable {
  public let id: String
  public var title: String
  public var message: String
  public var kind: ReminderCategoryKind
  public var trigger: ScheduleTriggerKind
  /// `"gentle"` (auto-defers during fullscreen/meetings) or `"strict"` (fires on time).
  public var urgency: String
  public var enabled: Bool
  public var isPreset: Bool
  var snoozedUntilEpochMs: Int64?

  public init(
    id: String = UUID().uuidString,
    title: String,
    message: String,
    kind: ReminderCategoryKind = .custom,
    trigger: ScheduleTriggerKind,
    urgency: String = "gentle",
    enabled: Bool = true,
    isPreset: Bool = false
  ) {
    self.id = id
    self.title = title
    self.message = message
    self.kind = kind
    self.trigger = trigger
    self.urgency = urgency
    self.enabled = enabled
    self.isPreset = isPreset
  }
}

private struct ReminderPersistedState: Codable {
  var rules: [ReminderRuleModel]
  var logDateKey: String
  var todayCountByRule: [String: Int]
  var todayTotalCompleted: Int
  var lifetimeCompleted: Int
  var followToFocusEnabled: Bool?
}

@MainActor
@Observable
public final class WellnessReminderCapabilityModule: PetCapabilityModule {
  public let descriptor = CapabilityModuleDescriptor(
    id: CapabilityModuleId.wellnessReminder,
    displayName: "定时提醒",
    tagline: "30分钟喝水 · 久坐伸展 · 自定义定点通知",
    detailDescription: "按活跃使用时长或指定时间提醒，全屏与会议期间自动避让。",
    categoryLabel: "健康陪伴",
    iconKind: .waterDrop,
    defaultEnabled: false
  )

  public private(set) var isActive: Bool = false
  public private(set) var rules: [ReminderRuleModel] = []
  public private(set) var todayCountByRule: [String: Int] = [:]
  public private(set) var todayTotalCompleted: Int = 0
  public private(set) var lifetimeCompleted: Int = 0

  @ObservationIgnored private var logDateKey: String = ""
  @ObservationIgnored private var storageURL: URL?
  @ObservationIgnored private weak var runtimeContext: CapabilityRuntimeContext?

  public var followToFocusEnabled = false {
    didSet { if isActive && oldValue != followToFocusEnabled { saveToDisk() } }
  }
  let deliveryCoordinator = ReminderDeliveryCoordinator()
  var snapshotExpandedRuleId: String?
  @ObservationIgnored private var deliveryTask: Task<Void, Never>?
  @ObservationIgnored private var arrivalTask: Task<Void, Never>?
  @ObservationIgnored private var reminderDance: PetAutonomyController.ReminderDancePlayback?
  @ObservationIgnored private var activationID: UUID?
  @ObservationIgnored private var danceAvailability = BasicDanceCatalog.Availability()
  @ObservationIgnored private var hiddenRestoreTask: Task<Void, Never>?
  @ObservationIgnored private var activeExperience: UUID?
  @ObservationIgnored private var suspension = CapabilitySuspension()
  @ObservationIgnored private var suspended = false
  @ObservationIgnored private var wakeAt: Date?
  @ObservationIgnored private var disabledHintCache: (loaded: Bool, value: String?) = (false, nil)

  public init() {}

  private static let pluginSceneScripts = [
    ("water", "喝水提醒"),
    ("stretch", "久坐伸展"),
    ("eyes", "护眼远眺"),
  ].map { kind, title in
    PetSceneScript(
      intentId: "plugin.reminder.\(kind)", displayName: title, playbackKind: .oneShot,
      pokePolicy: .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.22, bubbleTone: .speech, lines: [], dialogueKey: "reminder.poke.\(kind)", cooldownMs: 850
      )),
      petRubPolicy: .ignore,
      qbePolicy: nil
    )
  }

  func installExperience(context: CapabilityRuntimeContext) {
    runtimeContext = context
    context.kernel.registerScenario(PetExperienceScenario(module: self))
  }

  func presentExperience(_ kind: ReminderCategoryKind, context: ScenarioContext) async {
    if rules.isEmpty, let runtimeContext {
      storageURL = runtimeContext.dataDirectory(for: descriptor.id).appendingPathComponent("reminders.json")
      loadFromDiskOrSeedDefaults()
    }
    guard let rule = rules.first(where: { $0.kind == kind && $0.isPreset }) else { return }
    if kind == .water, isActive {
      triggerRuleTestNow(id: rule.id)
      return
    }
    let experience = UUID()
    activeExperience = experience
    defer { if activeExperience == experience { activeExperience = nil } }
    await runReminderPresentation(context: context, trigger: PetSignal(kind: "input.experience", source: .localUser,
      payload: ["ruleId": .string(rule.id), "title": .string(rule.title), "message": .string(rule.message),
                "presentationIntent": .string(resolvedReminderIntent(kind.rawValue, fallback: kind.presentationIntent))]))
  }

  public func activate(context: CapabilityRuntimeContext) {
    guard !isActive else { return }
    let directory = context.pluginPackDirectory(for: descriptor.id)
    guard context.pluginPacksRootDirectory == nil || directory != nil,
          context.mountPluginAssets(
            moduleId: descriptor.id, packDirectory: directory, sceneScripts: Self.pluginSceneScripts
          ) else { return }
    runtimeContext = context
    activationID = context.playbackActivation(for: descriptor.id)
    storageURL = context.dataDirectory(for: descriptor.id).appendingPathComponent("reminders.json")
    loadFromDiskOrSeedDefaults()
    rolloverDayIfNeeded()

    isActive = true
    PetChoiceBubbleController.shared.onStorySlotReleased = { [weak self] in
      Task { @MainActor [weak self] in self?.advanceDelivery() }
    }
    context.scheduler.onRuleDue = { [weak self] scheduled, date, missed, preview in
      self?.enqueueDue(scheduled, due: date, missed: missed, preview: preview)
    }
    context.scheduler.onPreCue = { [weak self] rule in self?.preCue(rule) }
    context.scheduler.onTick = { [weak self] in self?.rolloverDayIfNeeded() }
    context.scheduler.onOneShotFired = { [weak self] in self?.disableOneShotRuleAfterFire(ruleId: $0) }
    syncAllRulesToScheduler(context.scheduler)
  }

  public func deactivate(context: CapabilityRuntimeContext) {
    guard isActive else { return }
    isActive = false
    suspension = CapabilitySuspension()
    suspended = false
    disabledHintCache = (false, nil)
    PetChoiceBubbleController.shared.onStorySlotReleased = nil
    context.autonomyController?.clearReminderCompletion()
    context.scheduler.onRuleDue = nil
    context.scheduler.onPreCue = nil
    context.scheduler.onTick = nil
    context.scheduler.onOneShotFired = nil
    context.scheduler.unregisterAllRules(forModule: descriptor.id)
    deliveryTask?.cancel()
    deliveryTask = nil
    arrivalTask?.cancel()
    arrivalTask = nil
    if let activationID, let view = context.floatingStage.primaryActorPanel?.petView,
       view.playbackIdentity?.ownerActivationID == activationID, let autonomy = context.autonomyController {
      autonomy.exitPluginIntentForUnload(ownedIntents: [autonomy.currentPrimaryIntent])
    }
    cancelReminderDance()
    activationID = nil
    deliveryCoordinator.reset()
    PetChoiceBubbleController.shared.dismissReminderCard()
    if activeExperience != nil {
      context.kernel.director.cancelScenario(id: PetExperienceScenario.scenarioId)
    }
    restoreHiddenPetIfNeeded()
    context.unmountPluginAssets(moduleId: descriptor.id)
  }

  var nextReminder: (rule: ReminderRuleModel, seconds: Int)? {
    guard let scheduler = runtimeContext?.scheduler else { return nil }
    _ = scheduler.tickRevision
    return rules.compactMap { rule in
      scheduler.remainingSeconds(for: rule.id).map { (rule: rule, seconds: $0) }
    }.min { $0.seconds < $1.seconds }
  }

  var menuTitle: String {
    guard let next = nextReminder else { return "定时提醒（暂无启用规则）" }
    return "下个提醒：\(next.rule.title) · \(Self.menuCountdown(next.seconds))后"
  }

  public func homeSummaryBadge() -> String? {
    guard isActive else { return nil }
    guard let next = nextReminder else {
      return deliveryCoordinator.pendingCount > 0
        ? "\(deliveryCoordinator.pendingCount) 条待递送" : "已开启，暂无运行中的规则"
    }
    return "\(rules.filter(\.enabled).count) 条启用 · 下条 \(Self.menuCountdown(next.seconds))后"
  }

  private static func menuCountdown(_ seconds: Int) -> String {
    if seconds < 60 { return "\(max(1, seconds))秒" }
    if seconds < 3600 { return "\(Int(ceil(Double(seconds) / 60)))分" }
    return formatCompactCountdown(seconds)
  }

  public func disabledDataHint() -> String? {
    if disabledHintCache.loaded { return disabledHintCache.value }
    let hint: String?
    if let storageURL,
       let data = try? Data(contentsOf: storageURL),
       let saved = try? JSONDecoder().decode(ReminderPersistedState.self, from: data),
       saved.lifetimeCompleted > 0 || saved.rules.contains(where: { !$0.isPreset }) {
      hint = "已累计完成 \(saved.lifetimeCompleted) 次 · 保留 \(saved.rules.count) 条规则"
    } else {
      hint = nil
    }
    disabledHintCache = (true, hint)
    return hint
  }

  public func contributedTabs() -> [CapabilityTabDescriptor] {
    let activeCount = rules.filter(\.enabled).count
    return [
      CapabilityTabDescriptor(
        routeId: PetHubRouteId.reminderDashboard,
        moduleId: descriptor.id,
        title: "提醒",
        tooltip: "定时提醒 · \(activeCount) 条运行中",
        iconKind: .waterDrop,
        badgeCount: todayTotalCompleted > 0 ? todayTotalCompleted : nil,
        hasHighlightDot: activeCount > 0
      ),
    ]
  }

  public func makeTabView(routeId: String, context: CapabilityRuntimeContext) -> AnyView? {
    guard isActive, routeId == PetHubRouteId.reminderDashboard else { return nil }
    return AnyView(
      WellnessReminderDashboardView(
        module: self,
        scheduler: context.scheduler,
        themeController: context.themeController
      )
    )
  }

  public func quickSurfaceDescriptor(context: CapabilityRuntimeContext) -> CapabilityQuickSurfaceDescriptor? {
    guard isActive else { return nil }
    let activeCount = rules.filter(\.enabled).count
    let status: String
    if let next = nextReminder {
      status = "下条：\(next.rule.title) · \(Self.menuCountdown(next.seconds))后"
    } else {
      status = "已开启，暂无运行中的规则"
    }
    return CapabilityQuickSurfaceDescriptor(
      moduleId: descriptor.id,
      title: descriptor.displayName,
      statusLine: status,
      iconKind: .waterDrop,
      propAssetRelativePath: "props/reminder_water_badge.png",
      badgeCount: nil,
      hasHighlightDot: activeCount > 0,
      primaryRouteId: PetHubRouteId.reminderDashboard,
      supportsQuickFlyout: true,
      quickActions: [
        CapabilityQuickAction(
          id: "reminder.water_preview",
          title: "递水",
          tooltip: "立刻让奶蛙抱起水杯预演一次喝水提醒",
          isPrimary: false,
          dismissesQuickMenu: true
        ) { [weak self] in
          self?.triggerRuleTestNow(id: "preset.water")
        },
      ],
      inlineInputPlaceholder: "如：15分钟后提醒取外卖",
      inlineInputHandler: { [weak self] raw in
        guard let self, let parsed = NaturalReminderParser.parse(raw) else { return nil }
        let reply = self.handleNaturalReminder(parsed)
        if let reply {
          context.floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
          NativeAudioPlayer.shared.playFoley(.qbeSelect)
          context.floatingStage.showPrimaryBubble(reply, duration: 4.0)
        }
        return reply
      }
    )
  }

  public func makeQuickFlyoutView(
    context: CapabilityRuntimeContext,
    onDismissAll: @escaping @MainActor () -> Void,
    onInteract: @escaping @MainActor () -> Void
  ) -> AnyView? {
    guard isActive else { return nil }
    return AnyView(
      WellnessReminderQuickFlyoutView(
        module: self,
        scheduler: context.scheduler,
        themeController: context.themeController,
        onNaturalSubmit: { [weak self] raw in
          guard let self, let parsed = NaturalReminderParser.parse(raw) else { return nil }
          let reply = self.handleNaturalReminder(parsed)
          if let reply {
            context.floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
            NativeAudioPlayer.shared.playFoley(.qbeSelect)
            context.floatingStage.showPrimaryBubble(reply, duration: 4.0)
          }
          return reply
        },
        onOpenFullWorkspace: {
          onDismissAll()
          context.onExpandMainWindowToRoute?(PetHubRouteId.reminderDashboard)
        },
        onDismissAll: onDismissAll,
        onInteract: onInteract
      )
    )
  }

  // MARK: - Rule Management

  public func setRuleEnabled(id: String, enabled: Bool) {
    guard let idx = rules.firstIndex(where: { $0.id == id }) else { return }
    rules[idx].enabled = enabled
    if !enabled {
      rules[idx].snoozedUntilEpochMs = nil
      removeDelivery(for: id)
    }
    saveToDisk()
    if let scheduler = runtimeContext?.scheduler {
      syncRuleToScheduler(rules[idx], scheduler: scheduler)
    }
  }

  public func updateInterval(id: String, minutes: Int, activeUsageOnly: Bool? = nil) {
    guard let idx = rules.firstIndex(where: { $0.id == id }) else { return }
    let keepActiveOnly: Bool
    if let explicit = activeUsageOnly {
      keepActiveOnly = explicit
    } else if case .interval(_, let cur) = rules[idx].trigger {
      keepActiveOnly = cur
    } else {
      keepActiveOnly = true
    }
    rules[idx].trigger = .interval(minutes: max(1, minutes), activeUsageOnly: keepActiveOnly)
    saveToDisk()
    if let scheduler = runtimeContext?.scheduler {
      syncRuleToScheduler(rules[idx], scheduler: scheduler)
    }
  }

  public func addCustomCountdown(title: String, minutes: Int, urgency: String) {
    let clamped = max(1, min(240, minutes))
    let due = CoreClock.nowMs() + Int64(clamped) * 60_000
    _ = addCustomRule(title: title, trigger: .oneShot(fireAtEpochMs: due), urgency: urgency)
  }

  public func addCustomDailyClock(title: String, hour: Int, minute: Int, urgency: String) {
    _ = addCustomRule(title: title, trigger: .dailyClock(hour: max(0, min(23, hour)),
                                                       minute: max(0, min(59, minute)), weekdays: []), urgency: urgency)
  }

  @discardableResult
  public func addParsedNaturalReminder(_ parsed: ParsedNaturalReminder) -> Bool {
    addCustomRule(title: parsed.title, trigger: parsed.trigger, urgency: parsed.urgency)
  }

  func handleNaturalReminder(_ parsed: ParsedNaturalReminder) -> String? {
    guard isActive else {
      return dialogueLine("reminder.natural.disabled",
        fallback: "定时提醒模块现在关着呢，去「偏好 → 扩展模块」打开它，我就能帮你记着啦。")
    }
    guard addParsedNaturalReminder(parsed) else {
      return dialogueLine("reminder.natural.save_failed", fallback: "这条刚才没存进去。你再说一次，我重新记。")
    }
    return dialogueLine(
      "reminder.natural.confirmed", variables: ["summary": .string(parsed.confirmationSummary), "title": .string(parsed.title)],
      fallback: "记在小本本上了，{summary}我来提醒你「{title}」…"
    )
  }

  private func addCustomRule(title: String, trigger: ScheduleTriggerKind, urgency: String) -> Bool {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard isActive, !title.isEmpty else { return false }
    let message = dialogueLine("reminder.custom.prompt", variables: ["title": .string(title)], fallback: "到时间啦，{title}")
    let rule = ReminderRuleModel(title: title, message: message ?? title, trigger: trigger, urgency: urgency)
    rules.insert(rule, at: 0)
    guard saveToDisk() else {
      rules.removeFirst()
      return false
    }
    if let scheduler = runtimeContext?.scheduler { syncRuleToScheduler(rule, scheduler: scheduler) }
    return true
  }

  public func setUrgency(id: String, urgency: String) {
    guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
    rules[index].urgency = urgency
    saveToDisk()
    if let scheduler = runtimeContext?.scheduler { syncRuleToScheduler(rules[index], scheduler: scheduler) }
  }

  public func deleteRule(id: String) {
    guard let rule = rules.first(where: { $0.id == id }), !rule.isPreset else { return }
    rules.removeAll { $0.id == id }
    removeDelivery(for: id)
    saveToDisk()
    runtimeContext?.scheduler.unregisterRule(id: id)
    runtimeContext?.onShowToast?("已删除提醒")
  }

  public func triggerRuleTestNow(id: String) {
    guard isActive, let rule = rules.first(where: { $0.id == id }) else { return }
    deliveryCoordinator.enqueue(.init(rule: rule, expiresAt: Date().addingTimeInterval(30 * 60), manualPreview: true))
    advanceDelivery()
  }

  public func completeCheckIn(ruleId: String, showToast: Bool = false) {
    recordCheckIn(ruleId: ruleId)
    runtimeContext?.floatingStage.triggerPrimaryJellyImpulse(strength: 0.44)
    runtimeContext?.floatingStage.primaryActorPanel?.triggerCelebrationSparks()
    if showToast { runtimeContext?.onShowToast?("已完成") }
  }

  private func recordCheckIn(ruleId: String) {
    rolloverDayIfNeeded()
    todayCountByRule[ruleId, default: 0] += 1
    todayTotalCompleted += 1
    lifetimeCompleted += 1
    saveToDisk()

    runtimeContext?.scheduler.resetCountdown(ruleId: ruleId)
    runtimeContext?.awardGrowthXP(xp: 5, metricKey: "reminders_completed", metricDelta: 1)
  }

  func checkInFromDashboard(_ rule: ReminderRuleModel) {
    removeDelivery(for: rule.id)
    complete([rule])
  }

  public func waterCheckInCountToday() -> Int {
    rolloverDayIfNeeded()
    return todayCountByRule["preset.water"] ?? 0
  }

  internal func runReminderPresentation(context: ScenarioContext, trigger: PetSignal) async {
    let ruleId = trigger.payload["ruleId"]?.stringValue ?? "preset.water"
    let message = trigger.payload["message"]?.stringValue ??
      dialogueLine("reminder.preset.water.prompt", fallback: Self.presetCopy["preset.water"]!.headlessPrompt) ?? ""
    guard !Task.isCancelled else { return }
    if ruleId == "preset.water", let runtimeContext,
       playablePerformances(in: runtimeContext).contains(BasicDanceCatalog.water) {
      _ = context.perform(intent: BasicDanceCatalog.water)
    } else if let intent = trigger.payload["presentationIntent"]?.stringValue {
      _ = context.perform(intent: intent)
    }

    var options = [ChoiceOption(id: "done", label: "完成")]
    if trigger.source != .localUser || (isActive && rules.contains { $0.id == ruleId && $0.enabled }) {
      options.append(ChoiceOption(id: "snooze_5", label: "5分钟后"))
    }
    options.append(ChoiceOption(id: "dismiss", label: "知道了"))
    let spec = ChoicePromptSpec(
      title: message,
      options: options
    )
    let chosen = await context.presentChoice(spec, timeout: 45.0)
    PetChoiceBubbleController.shared.dismiss(promptId: spec.promptId)
    switch chosen {
    case "done":
      completeCheckIn(ruleId: ruleId, showToast: true)
      guard !Task.isCancelled else { return }
      let kind = rules.first(where: { $0.id == ruleId })?.kind ?? .custom
      _ = context.perform(intent: resolvedReminderIntent(kind.rawValue, fallback: "emotion.happy"), fallbackIntent: "idle.front")
      await context.wait(seconds: 1.3)
    case "snooze_5":
      runtimeContext?.scheduler.snooze(ruleId: ruleId, minutes: 5)
      guard !Task.isCancelled else { return }
      runtimeContext?.floatingStage.primaryActorPanel?.triggerJellyImpulse(strength: 0.28)
      if let line = dialogueLine("reminder.snooze", fallback: Self.headlessSnoozeLine) {
        runtimeContext?.onShowToast?(line)
      }
      await context.wait(seconds: 0.65)
    default:
      break
    }
  }

  // MARK: - Persistence & Scheduler Sync

  private func disableOneShotRuleAfterFire(ruleId: String) {
    guard let idx = rules.firstIndex(where: { $0.id == ruleId }) else { return }
    if case .oneShot = rules[idx].trigger {
      rules[idx].enabled = false
      rules[idx].snoozedUntilEpochMs = nil
      saveToDisk()
      runtimeContext?.scheduler.unregisterRule(id: ruleId)
    } else if !rules[idx].enabled {
      runtimeContext?.scheduler.unregisterRule(id: ruleId)
    }
  }

  private func syncAllRulesToScheduler(_ scheduler: PetSchedulerService) {
    scheduler.unregisterAllRules(forModule: descriptor.id)
    for rule in rules where rule.enabled {
      syncRuleToScheduler(rule, scheduler: scheduler)
    }
  }

  private func syncRuleToScheduler(_ rule: ReminderRuleModel, scheduler: PetSchedulerService) {
    if rule.enabled {
      scheduler.registerRule(ScheduledRule(
        id: rule.id,
        moduleId: descriptor.id,
        title: rule.title,
        message: rule.message,
        urgency: rule.urgency,
        trigger: rule.trigger,
        enabled: true
      ))
    } else {
      scheduler.unregisterRule(id: rule.id)
    }
  }

  private static let presetCopy: [String: (title: String, headlessPrompt: String)] = [
    "preset.water": ("喝口温水", "坐满半小时啦，去抿一口温水吧"),
    "preset.stretch": ("起来伸个懒腰", "专注一阵了，站起来晃晃肩颈吧"),
    "preset.eyes": ("20-20-20 护眼远眺", "盯屏幕有点久了，先看看 20 秒远处吧"),
  ]
  private static let headlessSnoozeLine = "行吧，5 分钟后我再来盯着你…"
  private static let headlessCompletionLines: [ReminderCategoryKind: String] = [
    .water: "嗯…看你乖乖喝水了，那我先闭嘴",
    .stretch: "算你听劝，脖子转两圈会舒服很多",
    .eyes: "眼睛松口气啦，继续加油",
    .custom: "好，这件帮你划掉啦",
  ]
  private static let headlessDismissLines: [ReminderCategoryKind: String] = [
    .water: "那你先忙，口渴了自己记得喝一口…",
    .stretch: "那你先忙，肩膀酸了记得晃两下…",
    .eyes: "那你先忙，眼睛累了记得远眺一会儿…",
    .custom: "那你先忙，忙完别忘掉就好…",
  ]

  private func presetPrompt(_ id: String) -> String? {
    guard let copy = Self.presetCopy[id] else { return nil }
    return dialogueLine("reminder.\(id).prompt", fallback: copy.headlessPrompt)
  }

  private func dialogueLine(
    _ key: String, variables: [String: JSONValue] = [:], fallback: @autoclosure () -> String
  ) -> String? {
    guard let context = runtimeContext else { return nil }
    let registry = context.kernel.packRegistry
    let catalog: [String: [DialogueEntry]]
    if registry.isPluginPackMounted(moduleId: descriptor.id) {
      catalog = registry.dialogueCatalog
    } else if let directory = context.pluginPackDirectory(for: descriptor.id),
              let pack = try? PackRegistry.loadManifestFromDirectory(directory) {
      // A manual experience or disabled response can read its copy without activating the plugin.
      catalog = pack.dialogue
    } else {
      catalog = [key: [DialogueEntry(text: fallback())]]
    }
    return registry.dialogueProvider.resolveText(forKey: key, variables: variables, catalog: catalog)
  }

  private func resolvedReminderIntent(_ action: String, fallback: String) -> String {
    guard let context = runtimeContext else { return fallback }
    let registry = context.kernel.packRegistry
    let formId = context.kernel.stateStore.profile.activeFormId
    let semantic = "plugin.reminder.\(action)"
    let preferred = registry.preferredIntent(semantic, fallback: fallback, formId: formId)
    guard preferred == semantic else { return preferred }
    return registry.resolvePerformance(intentId: semantic, forFormId: formId, audioAllowed: false)?.resolvedIntent ?? fallback
  }

  private func playReminderFoley(_ cue: PetFoleyCue) {
    let audio = NativeAudioPlayer.shared
    if runtimeContext?.pluginPacksRootDirectory == nil,
       runtimeContext?.kernel.packRegistry.isPluginPackMounted(moduleId: descriptor.id) != true {
      audio.playFoley(cue)
    } else {
      audio.playPluginAudio(owner: descriptor.id, cueKey: cue.rawValue, volumeMultiplier: cue.defaultVolumeScale)
    }
  }

  private func loadFromDiskOrSeedDefaults() {
    if let url = storageURL,
       let data = try? Data(contentsOf: url),
       let saved = try? JSONDecoder().decode(ReminderPersistedState.self, from: data),
       !saved.rules.isEmpty {
      rules = saved.rules.map { old in
        var rule = old
        if let copy = Self.presetCopy[rule.id] {
          rule.title = copy.title
          rule.message = presetPrompt(rule.id) ?? rule.message
        }
        return rule
      }
      followToFocusEnabled = saved.followToFocusEnabled ?? false
      logDateKey = saved.logDateKey
      todayCountByRule = saved.todayCountByRule
      todayTotalCompleted = saved.todayTotalCompleted
      lifetimeCompleted = saved.lifetimeCompleted
      return
    }
    rules = [
      ReminderRuleModel(
        id: "preset.water",
        title: Self.presetCopy["preset.water"]!.title,
        message: presetPrompt("preset.water") ?? Self.presetCopy["preset.water"]!.title,
        kind: .water,
        trigger: .interval(minutes: 30, activeUsageOnly: true),
        urgency: "gentle",
        enabled: true,
        isPreset: true
      ),
      ReminderRuleModel(
        id: "preset.stretch",
        title: Self.presetCopy["preset.stretch"]!.title,
        message: presetPrompt("preset.stretch") ?? Self.presetCopy["preset.stretch"]!.title,
        kind: .stretch,
        trigger: .interval(minutes: 45, activeUsageOnly: true),
        urgency: "gentle",
        enabled: true,
        isPreset: true
      ),
      ReminderRuleModel(
        id: "preset.eyes",
        title: Self.presetCopy["preset.eyes"]!.title,
        message: presetPrompt("preset.eyes") ?? Self.presetCopy["preset.eyes"]!.title,
        kind: .eyes,
        trigger: .interval(minutes: 20, activeUsageOnly: true),
        urgency: "gentle",
        enabled: false,
        isPreset: true
      ),
    ]
    logDateKey = Self.todayDateKey()
    todayCountByRule = [:]
    todayTotalCompleted = 0
    lifetimeCompleted = 0
    saveToDisk()
  }

  private func rolloverDayIfNeeded() {
    let today = Self.todayDateKey()
    if logDateKey != today {
      logDateKey = today
      todayCountByRule = [:]
      todayTotalCompleted = 0
      saveToDisk()
    }
  }

  @discardableResult
  private func saveToDisk() -> Bool {
    guard let url = storageURL else { return false }
    let state = ReminderPersistedState(
      rules: rules,
      logDateKey: logDateKey,
      todayCountByRule: todayCountByRule,
      todayTotalCompleted: todayTotalCompleted,
      lifetimeCompleted: lifetimeCompleted,
      followToFocusEnabled: followToFocusEnabled
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
      try encoder.encode(state).write(to: url, options: .atomic)
      return true
    } catch {
      return false
    }
  }

  private static func todayDateKey() -> String {
    let comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
    return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
  }

  public static func formatCompactCountdown(_ totalSeconds: Int) -> String {
    let clamped = max(0, totalSeconds)
    let h = clamped / 3600
    let m = (clamped % 3600) / 60
    let s = clamped % 60
    if h > 0 {
      return "\(h)小时\(m)分"
    }
    return String(format: "%02d:%02d", m, s)
  }
}


extension WellnessReminderCapabilityModule {
  func bindRuntime(_ context: CapabilityRuntimeContext) {
    runtimeContext = context
    storageURL = context.modulesRootDirectory.appendingPathComponent(descriptor.id).appendingPathComponent("reminders.json")
  }

  func handleSystemWillSleep() {
    suspended = true
    deliveryTask?.cancel()
    deliveryTask = nil
    arrivalTask?.cancel()
    arrivalTask = nil
    if reminderDance?.completed == true { deliveryCoordinator.markForegroundDanceCompleted() }
    cancelReminderDance()
    deliveryCoordinator.requeueForeground()
    PetChoiceBubbleController.shared.dismissReminderCard()
    restoreHiddenPetIfNeeded()
  }

  public func handleSystemDidWake() {
    suspended = false
    wakeAt = Date()
    rolloverDayIfNeededIfActive()
    advanceDelivery()
  }

  private func rolloverDayIfNeededIfActive() {
    if isActive { rolloverDayIfNeeded() }
  }

  var guardStatus: String {
    guard let context = runtimeContext else { return "已暂停" }
    let snapshot = context.arbitrationSnapshot()
    if deliveryCoordinator.pendingCount > 0 { return "\(deliveryCoordinator.pendingCount) 条待空闲后递送" }
    if snapshot.isGamingApp || snapshot.isMiniGameActive { return "游戏避让中" }
    if snapshot.isFullscreenOrMeeting { return "全屏自动避让中" }
    if snapshot.isSilentMode || snapshot.isPetHidden || suspended || nextReminder == nil { return "已暂停" }
    if case .interval(_, true) = nextReminder?.rule.trigger, context.scheduler.isActiveUsagePaused { return "离座已暂停" }
    if case .interval(_, true) = nextReminder?.rule.trigger { return "活跃计时中" }
    return "定时守候中"
  }

  private func enqueueDue(_ scheduled: ScheduledRule, due: Date, missed: Bool, preview: Bool) {
    guard isActive, scheduled.moduleId == descriptor.id,
          let rule = rules.first(where: { $0.id == scheduled.id }) else { return }
    let startsAt = missed ? (wakeAt ?? Date()).addingTimeInterval(3) : .distantPast
    // Wake eligibility is evaluated at wake time. Give the queued catch-up
    // enough time to clear the same foreground protections as regular reminders.
    let expiryBase = missed ? startsAt : due
    deliveryCoordinator.enqueue(.init(rule: rule, expiresAt: expiryBase.addingTimeInterval(Double(scheduled.ttlMs) / 1000),
                                      missedDuringSleep: missed, startsAt: startsAt, manualPreview: preview))
    scheduleDelivery()
  }

  private func preCue(_ rule: ScheduledRule) {
    guard isActive, rule.moduleId == descriptor.id, let context = runtimeContext else { return }
    let s = context.arbitrationSnapshot()
    guard s.currentIntent == "idle.front", !s.isMidairLocked, !s.isTransitionLocked,
          !s.isInteractingOrThinking, !s.isFullscreenOrMeeting, !s.isGamingApp,
          !s.isMiniGameActive, !s.isSilentMode, !s.isPetHidden, s.activeCardKind == .none else { return }
    context.floatingStage.triggerAttentionPreCue()
  }

  private func scheduleDelivery() {
    guard !suspended, deliveryTask == nil else { return }
    deliveryTask = Task { [weak self] in
      await Task.yield()
      while let self, !Task.isCancelled {
        self.advanceDelivery()
        guard self.deliveryCoordinator.pendingCount > 0 || self.reminderDance != nil else { break }
        try? await Task.sleep(for: .milliseconds(100))
      }
      if !Task.isCancelled { self?.deliveryTask = nil }
    }
  }

  func advanceDelivery(at now: Date = Date()) {
    guard isActive, !suspended, let context = runtimeContext else { return }
    let card = PetChoiceBubbleController.shared
    if let batch = deliveryCoordinator.foreground, batch.expiresAt < now {
      removeDelivery(for: batch.items[0].rule.id)
    }
    card.updateReminderQueueBadgeCount(deliveryCoordinator.pendingCount)
    guard arrivalTask == nil else { return }
    let snapshot = context.arbitrationSnapshot()
    if let playback = reminderDance, let batch = deliveryCoordinator.foreground {
      let blocked = blocksDanceDelivery(batch, on: snapshot)
      let playing = context.autonomyController?.isPlayingReminderDance(playback) == true
      if playback.completed {
        if !blocked && (playing || snapshot.isTransitionLocked) { return }
        deliveryCoordinator.markForegroundDanceCompleted()
        reminderDance = nil
        if !blocked, snapshot.currentIntent == "idle.front", let completed = deliveryCoordinator.foreground {
          showCard(completed, context: context)
          return
        }
      } else if !blocked && playing {
        return
      } else {
        cancelReminderDance()
      }
      deliveryCoordinator.requeueForeground(waitForVisible: snapshot.isPetHidden)
      if blocked { restoreHiddenPetIfNeeded() }
    }
    if let foreground = deliveryCoordinator.foreground {
      if snapshot.isPetHidden {
        card.dismissReminderCard()
        if foreground.strict || foreground.manualPreview {
          deliveryCoordinator.closeForeground()
        } else {
          deliveryCoordinator.requeueForeground()
        }
        _ = deliveryCoordinator.takeHiddenRestoration()
      } else if snapshot.isFullscreenOrMeeting || snapshot.isGamingApp ||
                  (foreground.completedDance && snapshot.isMiniGameActive) ||
                  (snapshot.isSilentMode && !foreground.strict && !foreground.manualPreview) {
        card.dismissReminderCard()
        deliveryCoordinator.requeueForeground()
        restoreHiddenPetIfNeeded()
      }
    }
    let live = context.arbitrationSnapshot()
    let catalog = danceAvailability.state(in: context.kernel.packRegistry, formId: context.kernel.stateStore.profile.activeFormId)
    let requiresDance = deliveryCoordinator.pendingCount > 0 && catalog != .empty
    switch deliveryCoordinator.advance(live, at: now, requiresDance: requiresDance) {
    case .wait: break
    case .requestIdle: context.autonomyController?.exitPerformanceForReminder()
    case .present(let batch):
      card.updateReminderQueueBadgeCount(deliveryCoordinator.pendingCount)
      present(batch, context: context)
    }
    if deliveryCoordinator.pendingCount > 0 {
      scheduleDelivery()
    } else if deliveryCoordinator.foreground == nil && hiddenRestoreTask == nil {
      restoreHiddenPetIfNeeded()
    }
  }

  private func playablePerformances(in context: CapabilityRuntimeContext) -> Set<String> {
    danceAvailability.performances(in: context.kernel.packRegistry, formId: context.kernel.stateStore.profile.activeFormId)
  }

  private func blocksDanceDelivery(
    _ batch: ReminderDeliveryCoordinator.Delivery, on snapshot: ReminderArbitrationSnapshot
  ) -> Bool {
    snapshot.isPetHidden || snapshot.isFullscreenOrMeeting || snapshot.isGamingApp ||
      snapshot.isMiniGameActive || snapshot.isMidairLocked || snapshot.isInteractingOrThinking ||
      snapshot.activeCardKind != .none || (snapshot.isSilentMode && !batch.strict && !batch.manualPreview)
  }

  private func present(_ batch: ReminderDeliveryCoordinator.Delivery, context: CapabilityRuntimeContext) {
    hiddenRestoreTask?.cancel()
    hiddenRestoreTask = nil
    if batch.strict, PetChoiceBubbleController.shared.activeCardKind == .gentleReminder {
      PetChoiceBubbleController.shared.dismissReminderCard()
    }
    if batch.revealPet { context.floatingStage.setActive(true) }
    if followToFocusEnabled, batch.allowsFollowLeap,
       PetChoiceBubbleController.shared.activeCardKind == .none,
       let autonomy = context.autonomyController, autonomy.shouldLeapForReminder {
      arrivalTask = Task { [weak self, weak context] in
        guard let self, let context else { return }
        await autonomy.leapForReminder {
          let live = context.arbitrationSnapshot()
          return live.isFullscreenOrMeeting || live.isGamingApp || live.isMiniGameActive
        }
        guard !Task.isCancelled else { return }
        self.arrivalTask = nil
        let live = context.arbitrationSnapshot()
        if self.blocksDanceDelivery(batch, on: live) || live.isTransitionLocked {
          self.deliveryCoordinator.requeueForeground(waitForVisible: live.isPetHidden)
          self.restoreHiddenPetIfNeeded()
          self.advanceDelivery()
        } else {
          self.playDanceOrShowCard(batch, context: context)
        }
      }
    } else {
      playDanceOrShowCard(batch, context: context)
    }
  }

  private func playDanceOrShowCard(_ batch: ReminderDeliveryCoordinator.Delivery, context: CapabilityRuntimeContext) {
    guard batch.expiresAt >= Date() else {
      removeDelivery(for: batch.items[0].rule.id)
      return
    }
    let available = playablePerformances(in: context)
    let intent = batch.items.first?.rule.kind == .water && available.contains(BasicDanceCatalog.water)
      ? BasicDanceCatalog.water : available.subtracting([BasicDanceCatalog.water]).randomElement()
    if intent == nil, !batch.completedDance,
       danceAvailability.state(in: context.kernel.packRegistry, formId: context.kernel.stateStore.profile.activeFormId) == .validating,
       available.isEmpty {
      deliveryCoordinator.requeueForeground()
      scheduleDelivery()
      return
    }
    if intent == nil && !batch.completedDance {
      showCard(batch, context: context)
      return
    }
    let live = context.arbitrationSnapshot()
    guard !blocksDanceDelivery(batch, on: live), !live.isTransitionLocked, live.currentIntent == "idle.front" else {
      deliveryCoordinator.requeueForeground(waitForVisible: live.isPetHidden)
      restoreHiddenPetIfNeeded()
      scheduleDelivery()
      return
    }
    if batch.completedDance {
      showCard(batch, context: context)
      return
    }
    guard let intent, let playback = context.autonomyController?.startReminderDance(intent, owner: activationID) else {
      deliveryCoordinator.requeueForeground()
      scheduleDelivery()
      return
    }
    reminderDance = playback
    scheduleDelivery()
  }

  private func cancelReminderDance() {
    guard let playback = reminderDance else { return }
    reminderDance = nil
    runtimeContext?.autonomyController?.cancelReminderDance(playback)
  }

  private func showCard(_ batch: ReminderDeliveryCoordinator.Delivery, context: CapabilityRuntimeContext) {
    guard let anchor = context.activePetScreenFrame() else {
      if batch.completedDance {
        deliveryCoordinator.requeueForeground()
        scheduleDelivery()
      } else {
        deliveryCoordinator.closeForeground()
      }
      restoreHiddenPetIfNeeded()
      return
    }
    let stage = context.floatingStage
    if !batch.beacon {
      let strength: CGFloat = batch.strict ? 0.34 : (batch.items[0].rule.kind == .stretch ? 0.30 : 0.24)
      stage.dismissPrimaryBubble()
      stage.triggerPrimaryJellyImpulse(strength: strength)
      stage.emitParticles(.attentionRipple(emphasized: batch.strict))
      let audible = context.settingsStore.settings.petPolicy.initiativeLevel != .silent
      if audible { playReminderFoley(.qbeBead) }
      if batch.strict {
        arrivalTask = Task { [weak self, weak context] in
          try? await Task.sleep(for: .milliseconds(220))
          guard !Task.isCancelled, let self, let context else { return }
          self.arrivalTask = nil
          guard self.deliveryCoordinator.foreground == batch else { return }
          let live = context.arbitrationSnapshot()
          if !live.isMidairLocked && !live.isTransitionLocked {
            context.floatingStage.triggerPrimaryJellyImpulse(strength: strength)
            if !live.isSilentMode { self.playReminderFoley(.qbeSelect) }
          }
          self.advanceDelivery()
        }
      }
    }
    let primary: String
    switch batch.items[0].rule.kind {
    case .water: primary = "去喝一口"
    case .stretch: primary = "起来晃晃"
    case .eyes: primary = "眺望一下"
    case .custom: primary = "好，去做"
    }
    let spec = ReminderCardSpec(title: batch.title, message: batch.message, primaryLabel: primary, isStrict: batch.strict)
    let selected: @MainActor (String) -> Void = { [weak self] option in self?.handleSelection(option, delivery: batch) }
    if batch.beacon {
      PetChoiceBubbleController.shared.presentStrictReminderBeacon(spec: spec, anchorFrame: anchor, theme: context.themeController, onSelect: selected)
    } else {
      PetChoiceBubbleController.shared.presentReminderCard(spec: spec, anchorFrame: anchor, theme: context.themeController, onSelect: selected)
    }
  }

  private func handleSelection(_ option: String, delivery: ReminderDeliveryCoordinator.Delivery) {
    guard let context = runtimeContext, deliveryCoordinator.foreground == delivery else { return }
    deliveryCoordinator.closeForeground()
    let rules = delivery.items.map(\.rule)
    switch option {
    case "done": complete(rules)
    case "snooze_5":
      for rule in rules { snooze(rule) }
      context.floatingStage.triggerPrimaryJellyImpulse(strength: 0.24)
      playReminderFoley(.qbeBead)
      if let line = dialogueLine("reminder.snooze", fallback: Self.headlessSnoozeLine) {
        context.floatingStage.showPrimaryBubble(line, owner: descriptor.id)
      }
    case "dismiss":
      let kind = (rules.count == 1 ? rules.first?.kind : nil) ?? .custom
      if let line = dialogueLine("reminder.dismiss.\(kind.rawValue)", fallback: Self.headlessDismissLines[kind]!) {
        context.floatingStage.showPrimaryBubble(line, owner: descriptor.id)
      }
    default: break
    }
    advanceDelivery()
    if deliveryCoordinator.foreground == nil {
      scheduleHiddenRestoration(after: option == "timeout" ? 0 : 2.6)
    }
  }

  private func snooze(_ rule: ReminderRuleModel) {
    guard let context = runtimeContext, let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
    if case .oneShot = rules[index].trigger {
      let due = CoreClock.nowMs() + 5 * 60_000
      rules[index].trigger = .oneShot(fireAtEpochMs: due)
      rules[index].snoozedUntilEpochMs = due
      rules[index].enabled = true
      saveToDisk()
      syncRuleToScheduler(rules[index], scheduler: context.scheduler)
    } else if rules[index].enabled {
      context.scheduler.snooze(ruleId: rule.id, minutes: 5)
    } else {
      context.scheduler.registerRule(.init(
        id: rule.id, moduleId: descriptor.id, title: rule.title, message: rule.message,
        urgency: rule.urgency, trigger: .oneShot(fireAtEpochMs: CoreClock.nowMs() + 5 * 60_000)
      ))
    }
  }

  private func complete(_ completed: [ReminderRuleModel]) {
    guard let context = runtimeContext, let rule = completed.last else { return }
    for item in completed {
      recordCheckIn(ruleId: item.id)
      if case .oneShot = item.trigger { disableOneShotRuleAfterFire(ruleId: item.id) }
    }
    if let autonomy = context.autonomyController {
      autonomy.setAffectDrive(.mood, to: autonomy.affectState.mood + 4)
      autonomy.setAffectDrive(.affection, to: autonomy.affectState.affection + 1)
      // A queued rule needs the same stage for its own cue.
      if deliveryCoordinator.pendingCount == 0 {
        let intent: String
        if todayTotalCompleted.isMultiple(of: 6) {
          intent = resolvedReminderIntent("milestone_grand", fallback: "emotion.laugh")
        } else if todayTotalCompleted.isMultiple(of: 3) {
          intent = resolvedReminderIntent("milestone", fallback: "dance.hip")
        } else {
          intent = resolvedReminderIntent(rule.kind.rawValue, fallback: "emotion.happy")
        }
        autonomy.playReminderCompletion(intent)
      }
    }
    context.floatingStage.primaryActorPanel?.triggerCelebrationSparks()
    playReminderFoley(.qbeSelect)
    if let line = dialogueLine("reminder.complete.\(rule.kind.rawValue)", fallback: Self.headlessCompletionLines[rule.kind]!) {
      context.floatingStage.showPrimaryBubble(line, owner: descriptor.id)
    }
  }

  private func removeDelivery(for id: String) {
    deliveryCoordinator.remove(ruleId: id)
    if deliveryCoordinator.foreground?.items.contains(where: { $0.rule.id == id }) == true {
      arrivalTask?.cancel()
      arrivalTask = nil
      cancelReminderDance()
      deliveryCoordinator.requeueForeground()
      deliveryCoordinator.remove(ruleId: id)
      PetChoiceBubbleController.shared.dismissReminderCard()
      restoreHiddenPetIfNeeded()
      scheduleDelivery()
    }
  }

  private func scheduleHiddenRestoration(after seconds: TimeInterval) {
    guard deliveryCoordinator.shouldRestoreHiddenAfterReminder else { return }
    hiddenRestoreTask?.cancel()
    hiddenRestoreTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(seconds))
      guard !Task.isCancelled, let self, self.deliveryCoordinator.foreground == nil else { return }
      self.restoreHiddenPetIfNeeded()
    }
  }

  private func restoreHiddenPetIfNeeded() {
    hiddenRestoreTask?.cancel()
    hiddenRestoreTask = nil
    if deliveryCoordinator.takeHiddenRestoration() { runtimeContext?.floatingStage.setActive(false) }
  }
}

extension WellnessReminderCapabilityModule: WindowPresentationCapability, SystemLifecycleObservingCapability,
  NaturalCommandHandlingCapability {
  public var windowRoute: String { PetHubRouteId.reminderDashboard }
  public var routeAlias: String { "reminder" }

  public func handleLifecycle(_ event: CapabilityLifecycleEvent) {
    guard let paused = suspension.update(event), event != .willUnload else { return }
    if paused { handleSystemWillSleep() } else { handleSystemDidWake() }
  }

  public func handleNaturalCommand(_ input: String) -> String? {
    NaturalReminderParser.parse(input).flatMap(handleNaturalReminder)
  }

  public func disabledCommandResponse(_ input: String) -> String? {
    guard !isActive else { return nil }
    return handleNaturalCommand(input)
  }
}
