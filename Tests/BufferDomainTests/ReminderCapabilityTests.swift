import AppKit
import PetCore
import SettingsDomain
import SwiftUI
import XCTest
@testable import JaxBufferApp

@MainActor
final class ReminderCapabilityTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_795_530_000)

  func testNaturalCountdownAndUrgency() throws {
    let samples: [(String, Int, String, String)] = [
      ("15分钟后提醒我取外卖", 15, "取外卖", "strict"),
      ("半小时后提醒喝水", 30, "喝水", "gentle"),
      ("1小时后提醒我开会", 60, "开会", "strict"),
      ("1小时30分后提醒我取书", 90, "取书", "gentle"),
      ("10分后叫我收衣服", 10, "收衣服", "gentle"),
      ("remind me in 20 min to stretch", 20, "stretch", "gentle"),
      ("Remind me in 1 hour to join the meeting", 60, "join the meeting", "strict"),
    ]
    for (input, minutes, title, urgency) in samples {
      let result = try XCTUnwrap(NaturalReminderParser.parse(input, now: now), input)
      XCTAssertEqual(result.title, title)
      XCTAssertEqual(result.urgency, urgency)
      XCTAssertEqual(result.trigger, .oneShot(fireAtEpochMs: Int64(now.timeIntervalSince1970) * 1000 + Int64(minutes) * 60_000))
    }
  }

  func testDailyAndNextClockOccurrence() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
    let start = try XCTUnwrap(calendar.date(from: .init(year: 2026, month: 12, day: 9, hour: 16)))
    let daily = try XCTUnwrap(NaturalReminderParser.parse("每天18:30提醒我下班", now: start, calendar: calendar))
    XCTAssertEqual(daily.trigger, .dailyClock(hour: 18, minute: 30, weekdays: []))
    let medicine = try XCTUnwrap(NaturalReminderParser.parse("每日早上9点提醒吃药", now: start, calendar: calendar))
    XCTAssertEqual(medicine.trigger, .dailyClock(hour: 9, minute: 0, weekdays: []))
    XCTAssertEqual(medicine.urgency, "strict")
    let examples: [(String, Int, Int, Int)] = [
      ("下午3点半提醒我开站会", 10, 15, 30), ("今晚20点提醒我收衣服", 9, 20, 0),
      ("18:30提醒我下班", 9, 18, 30), ("明天早上9点提醒我吃药", 10, 9, 0),
    ]
    for (sentence, day, hour, minute) in examples {
      let date = try XCTUnwrap(calendar.date(from: .init(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
      let result = try XCTUnwrap(NaturalReminderParser.parse(sentence, now: start, calendar: calendar))
      XCTAssertEqual(result.trigger, .oneShot(fireAtEpochMs: Int64(date.timeIntervalSince1970) * 1000), sentence)
    }
  }

  func testNaturalParserRejectsConversationAndInvalidTime() {
    for input in ["你今天开心吗？", "我15分钟后取外卖", "提醒我开会", "每天24:00提醒我", "每天18:60提醒开会",
                  "0分钟后提醒我喝水", "1小时99分后提醒我取货", "我说15分钟后提醒我喝水", "15分钟后提醒我。"] {
      XCTAssertNil(NaturalReminderParser.parse(input), input)
    }
  }

  func testMidairRecoveryUsesUrgencySpecificDelay() throws {
    for strict in [false, true] {
      let coordinator = ReminderDeliveryCoordinator()
      var state = ReminderArbitrationSnapshot()
      state.isMidairLocked = true
      coordinator.enqueue(item("air", strict: strict))
      XCTAssertEqual(step(coordinator, state, 0), .wait)
      state.isMidairLocked = false
      XCTAssertEqual(step(coordinator, state, 1), .wait)
      let cooldown = strict ? 0.4 : 1.5
      XCTAssertEqual(step(coordinator, state, 1 + cooldown - 0.01), .wait)
      XCTAssertEqual(try delivered(step(coordinator, state, 1 + cooldown + 0.001)).strict, strict)
    }
  }

  func testInteractionRecoveryAndStrictBeacon() throws {
    for strict in [false, true] {
      let coordinator = ReminderDeliveryCoordinator()
      var state = ReminderArbitrationSnapshot()
      state.isInteractingOrThinking = true
      coordinator.enqueue(item("touch", strict: strict))
      XCTAssertEqual(step(coordinator, state, 0), .wait)
      state.isInteractingOrThinking = false
      XCTAssertEqual(step(coordinator, state, 2), .wait)
      XCTAssertEqual(step(coordinator, state, strict ? 2.99 : 4.49), .wait)
      XCTAssertFalse(try delivered(step(coordinator, state, strict ? 3 : 4.5)).beacon)
    }
    let coordinator = ReminderDeliveryCoordinator()
    var state = ReminderArbitrationSnapshot()
    state.isInteractingOrThinking = true
    state.activeInteractionDurationSec = 14.99
    coordinator.enqueue(item("urgent", strict: true))
    XCTAssertEqual(step(coordinator, state, 0), .wait)
    state.activeInteractionDurationSec = 15.1
    let batch = try delivered(step(coordinator, state, 1))
    XCTAssertTrue(batch.beacon)
    XCTAssertFalse(batch.allowsFollowLeap)
  }

  func testPerformanceGentleCoastAndSafetyCapStrictOverlayAndGracefulExit() throws {
    let coordinator = ReminderDeliveryCoordinator()
    var state = ReminderArbitrationSnapshot()
    state.currentIntent = "dance.hip"
    state.isUserTriggeredPerformance = true
    coordinator.enqueue(item("gentle"))
    XCTAssertEqual(step(coordinator, state, 0), .wait)
    coordinator.enqueue(item("strict", strict: true))
    let overlay = try delivered(step(coordinator, state, 1))
    XCTAssertTrue(overlay.overlay)
    XCTAssertFalse(overlay.allowsFollowLeap)
    coordinator.closeForeground()
    state.currentIntent = "idle.front"
    XCTAssertEqual(step(coordinator, state, 2), .wait)
    XCTAssertEqual(step(coordinator, state, 3.19), .wait)
    XCTAssertFalse(try delivered(step(coordinator, state, 3.201)).overlay)

    coordinator.closeForeground()
    state.currentIntent = "walk.strut"
    state.isUserTriggeredPerformance = false
    coordinator.enqueue(item("strict", strict: true))
    XCTAssertEqual(step(coordinator, state, 4), .requestIdle)
    XCTAssertEqual(step(coordinator, state, 5), .wait)
    state.currentIntent = "idle.front"
    state.isTransitionLocked = true
    XCTAssertEqual(step(coordinator, state, 6), .wait)
    state.isTransitionLocked = false
    XCTAssertFalse(try delivered(step(coordinator, state, 7)).overlay)

    coordinator.closeForeground()
    state.currentIntent = "action.rain_walk"
    coordinator.enqueue(item("long"))
    XCTAssertEqual(step(coordinator, state, 8), .wait)
    XCTAssertTrue(try delivered(step(coordinator, state, 28)).overlay)
  }

  func testManualPreviewCanFollowUnlessItOverlaysPerformance() throws {
    let coordinator = ReminderDeliveryCoordinator()
    var state = ReminderArbitrationSnapshot()
    state.isSilentMode = true
    var preview = item("preview")
    preview.manualPreview = true

    coordinator.enqueue(preview)
    XCTAssertTrue(try delivered(step(coordinator, state, 0)).allowsFollowLeap)

    coordinator.closeForeground()
    state.currentIntent = "dance.hip"
    coordinator.enqueue(preview)
    let overlay = try delivered(step(coordinator, state, 1))
    XCTAssertTrue(overlay.overlay)
    XCTAssertFalse(overlay.allowsFollowLeap)
  }

  func testDanceRequiredRemindersStayQueuedAtOverlayAndBeaconThresholds() throws {
    let coordinator = ReminderDeliveryCoordinator()
    var state = ReminderArbitrationSnapshot()
    state.currentIntent = "walk.strut"
    state.isUserTriggeredPerformance = true
    coordinator.enqueue(item("gentle"))
    coordinator.enqueue(item("strict", strict: true))
    XCTAssertEqual(coordinator.advance(state, at: now, requiresDance: true), .wait)
    XCTAssertEqual(coordinator.advance(state, at: now.addingTimeInterval(20), requiresDance: true), .wait)

    state.currentIntent = "idle.front"
    state.isUserTriggeredPerformance = false
    state.isInteractingOrThinking = true
    state.activeInteractionDurationSec = 15
    XCTAssertEqual(coordinator.advance(state, at: now.addingTimeInterval(21), requiresDance: true), .wait)
    state.isInteractingOrThinking = false
    XCTAssertEqual(coordinator.advance(state, at: now.addingTimeInterval(22), requiresDance: true), .wait)
    let delivery = try delivered(coordinator.advance(state, at: now.addingTimeInterval(23), requiresDance: true))
    XCTAssertEqual(delivery.title, "strict")
    XCTAssertFalse(delivery.overlay)
    XCTAssertFalse(delivery.beacon)
    XCTAssertEqual(coordinator.pendingRuleIds, ["gentle"])
  }

  func testExternalAndBuiltInGamesWaitAndFuseFollow() throws {
    let coordinator = ReminderDeliveryCoordinator()
    var state = ReminderArbitrationSnapshot()
    state.isGamingApp = true
    coordinator.enqueue(item("water"))
    coordinator.enqueue(item("meeting", strict: true))
    XCTAssertEqual(step(coordinator, state, 0), .wait)
    state.isGamingApp = false
    state.isFullscreenOrMeeting = true
    XCTAssertEqual(step(coordinator, state, 1), .wait)
    state.isFullscreenOrMeeting = false
    XCTAssertEqual(step(coordinator, state, 2), .wait)
    XCTAssertEqual(step(coordinator, state, 2.59), .wait)
    let strict = try delivered(step(coordinator, state, 2.601))
    XCTAssertTrue(strict.strict)
    XCTAssertFalse(strict.allowsFollowLeap)
    coordinator.closeForeground()
    XCTAssertEqual(step(coordinator, state, 4.99), .wait)
    XCTAssertFalse(try delivered(step(coordinator, state, 5)).allowsFollowLeap)

    coordinator.closeForeground()
    state.isMiniGameActive = true
    coordinator.enqueue(item("next"))
    coordinator.enqueue(item("deadline", strict: true))
    XCTAssertEqual(step(coordinator, state, 6), .wait)
    coordinator.notifyMiniGameRoundEnded()
    let endOfRound = try delivered(step(coordinator, state, 7))
    XCTAssertTrue(endOfRound.strict)
    XCTAssertFalse(endOfRound.allowsFollowLeap)
    coordinator.closeForeground()
    XCTAssertEqual(step(coordinator, state, 9.99), .wait)
    XCTAssertFalse(try delivered(step(coordinator, state, 10)).strict)
  }

  func testSingleCardMutexStrictPreemptionAndPerRuleFIFO() throws {
    let coordinator = ReminderDeliveryCoordinator()
    var state = ReminderArbitrationSnapshot()
    state.activeCardKind = .storyQBE
    coordinator.enqueue(item("water"))
    coordinator.enqueue(item("water"))
    XCTAssertEqual(step(coordinator, state, 0), .wait)
    XCTAssertEqual(coordinator.pendingCount, 1)
    state.activeCardKind = .none
    XCTAssertEqual(try delivered(step(coordinator, state, 1)).title, "water")
    state.activeCardKind = .gentleReminder
    coordinator.enqueue(item("strict", strict: true))
    XCTAssertEqual(try delivered(step(coordinator, state, 2)).title, "strict")
    XCTAssertEqual(coordinator.pendingCount, 1)
    XCTAssertEqual(coordinator.pendingRuleIds, ["water"])
    state.activeCardKind = .strictReminder
    coordinator.enqueue(item("eyes"))
    coordinator.enqueue(item("strict2", strict: true))
    XCTAssertEqual(step(coordinator, state, 3), .wait)
    XCTAssertEqual(coordinator.pendingCount, 3)
    coordinator.closeForeground()
    state.activeCardKind = .none
    XCTAssertEqual(try delivered(step(coordinator, state, 3)).title, "strict2")
    coordinator.closeForeground()
    let water = try delivered(step(coordinator, state, 4))
    XCTAssertEqual(water.items.map(\.rule.id), ["water"])
    XCTAssertEqual(water.message, water.items[0].rule.message)
    coordinator.closeForeground()
    XCTAssertEqual(try delivered(step(coordinator, state, 5)).items.map(\.rule.id), ["eyes"])
  }

  func testTransitionLockAlwaysWins() throws {
    let coordinator = ReminderDeliveryCoordinator()
    var state = ReminderArbitrationSnapshot()
    state.isTransitionLocked = true
    coordinator.enqueue(item("strict", strict: true))
    XCTAssertEqual(step(coordinator, state, 20), .wait)
    state.isTransitionLocked = false
    XCTAssertTrue(try delivered(step(coordinator, state, 20)).strict)
  }

  func testStrictReminderWaitsForManualBasicDanceBeforeItsOwnCue() throws {
    let coordinator = ReminderDeliveryCoordinator()
    var state = ReminderArbitrationSnapshot()
    state.currentIntent = "dance.victory"
    state.isUserTriggeredPerformance = true
    coordinator.enqueue(item("deadline", strict: true))
    XCTAssertEqual(step(coordinator, state, 0), .wait)
    state.currentIntent = "idle.front"
    state.isUserTriggeredPerformance = false
    let delivery = try delivered(step(coordinator, state, 5))
    XCTAssertTrue(delivery.strict)
    XCTAssertFalse(delivery.overlay)
  }

  func testHiddenSilentStrictRevealRestoreAndSeparateWakeReminders() throws {
    let coordinator = ReminderDeliveryCoordinator()
    var state = ReminderArbitrationSnapshot()
    state.isPetHidden = true
    state.isSilentMode = true
    coordinator.enqueue(item("water"))
    XCTAssertEqual(step(coordinator, state, 0), .wait)
    coordinator.enqueue(item("deadline", strict: true))
    let visible = try delivered(step(coordinator, state, 1))
    XCTAssertTrue(visible.revealPet)
    XCTAssertTrue(coordinator.shouldRestoreHiddenAfterReminder)
    coordinator.closeForeground()
    XCTAssertTrue(coordinator.takeHiddenRestoration())
    XCTAssertFalse(coordinator.takeHiddenRestoration())
    coordinator.enqueue(.init(rule: item("expired", strict: true).rule, expiresAt: now))
    for id in ["medicine", "meeting"] {
      coordinator.enqueue(.init(rule: item(id, strict: true).rule, missedDuringSleep: true, startsAt: now.addingTimeInterval(10)))
    }
    XCTAssertEqual(step(coordinator, state, 9.99), .wait)
    let medicine = try delivered(step(coordinator, state, 10))
    XCTAssertEqual(medicine.message, "刚才电脑休眠时错过了：medicine\n\(medicine.items[0].rule.message)")
    coordinator.closeForeground()
    XCTAssertEqual(try delivered(step(coordinator, state, 10)).title, "meeting")
    XCTAssertEqual(coordinator.pendingRuleIds, ["water"])
  }

  func testSchedulerWakeCatchupTTLActiveResetAndSixSecondCue() {
    let scheduler = PetSchedulerService()
    var events: [(String, Bool)] = []
    var cues: [String] = []
    scheduler.onRuleDue = { rule, _, missed, _ in events.append((rule.id, missed)) }
    scheduler.onPreCue = { cues.append($0.id) }
    let wake = now.addingTimeInterval(2400)
    let epoch = Int64(now.timeIntervalSince1970 * 1000)
    for (id, urgency, offset) in [("stale", "strict", 60), ("fresh", "strict", 1800), ("gentle", "gentle", 2200)] {
      scheduler.registerRule(.init(id: id, moduleId: "wellness", title: id, message: id, urgency: urgency,
                                   trigger: .oneShot(fireAtEpochMs: epoch + Int64(offset) * 1000)))
    }
    scheduler.registerRule(.init(id: "water", moduleId: "wellness", title: "water", message: "",
                                 trigger: .interval(minutes: 1, activeUsageOnly: true)))
    scheduler.stepTick(dt: 54, nowDate: now, hidIdleSeconds: 0)
    XCTAssertEqual(cues, ["water"])
    scheduler.stepTick(dt: 0.1, nowDate: now, hidIdleSeconds: 0)
    XCTAssertEqual(cues, ["water"])
    scheduler.setSuspendedForSystemSleep(true, now: now)
    scheduler.setSuspendedForSystemSleep(false, now: wake)
    XCTAssertEqual(events.map(\.0), ["fresh"])
    XCTAssertEqual(events.map(\.1), [true])
    XCTAssertEqual(scheduler.remainingSeconds(for: "water"), 60)
  }

  func testFollowPlacementClearanceHeadroomAndNearSkip() {
    let screen = CGRect(x: 0, y: 30, width: 1440, height: 830)
    let old = CGRect(x: 12, y: 42, width: 196, height: 196)
    let cursor = CGPoint(x: 1400, y: 830)
    let target = FollowFocusPlacement.computeTarget(cursor: cursor, activeWindowFrame: screen, visibleFrame: screen,
                                                      currentPetFrame: old, panelSize: old.size, footLocalY: 17)
    let rect = CGRect(origin: target.origin, size: old.size)
    XCTAssertTrue(target.shouldLeap)
    XCTAssertFalse(rect.insetBy(dx: -10, dy: -10).contains(cursor))
    XCTAssertGreaterThanOrEqual(screen.maxY - rect.maxY, 150)
    XCTAssertTrue(screen.insetBy(dx: 12, dy: 12).contains(rect))
    XCTAssertFalse(FollowFocusPlacement.computeTarget(cursor: .init(x: 110, y: 150), activeWindowFrame: nil,
            visibleFrame: screen, currentPetFrame: old, panelSize: old.size, footLocalY: 17).shouldLeap)
    XCTAssertFalse(FollowFocusPlacement.computeTarget(cursor: cursor, activeWindowFrame: nil,
            visibleFrame: screen, currentPetFrame: old, panelSize: old.size, footLocalY: 17, isFocusProtected: true).shouldLeap)

    let secondary = CGRect(x: -1280, y: -130, width: 1280, height: 800)
    let enlarged = CGSize(width: 392, height: 392)
    let crossCursor = CGPoint(x: -1260, y: 645)
    let cross = FollowFocusPlacement.computeTarget(cursor: crossCursor, activeWindowFrame: nil, visibleFrame: secondary,
                                                     currentPetFrame: old, panelSize: enlarged, footLocalY: 34)
    let crossRect = CGRect(origin: cross.origin, size: enlarged)
    XCTAssertTrue(cross.shouldLeap)
    XCTAssertTrue(secondary.insetBy(dx: 12, dy: 12).contains(crossRect))
    XCTAssertGreaterThanOrEqual(secondary.maxY - crossRect.maxY, 150)
    XCTAssertFalse(crossRect.contains(crossCursor))
  }

  func testFiveScaleTiersBoundsAndSidePeek() throws {
    XCTAssertEqual(PetScaleTier.allCases.map(\.scale), [0.85, 1, 1.25, 1.60, 2])
    XCTAssertEqual([0.91, 0.92, 1.12, 1.42, 1.80].map(PetScaleTier.init(scale:)), PetScaleTier.allCases)
    XCTAssertEqual(PetPresentationSettings(petScale: 3).petScale, 2.2)
    let stored = try JSONDecoder().decode(PetPresentationSettings.self, from: Data(#"{"petScale":2.4}"#.utf8))
    XCTAssertEqual(stored.petScale, 2.2)

    let visible = CGRect(x: 0, y: 30, width: 1000, height: 720)
    let old = CGRect(x: 792, y: 540, width: 196, height: 196)
    let enlarged = DesktopFloatingStageAdapter.scaledPanelFrame(from: old, scale: 2, visibleFrame: visible)
    XCTAssertTrue(visible.insetBy(dx: 12, dy: 12).contains(enlarged))
    XCTAssertEqual(enlarged.width, DesktopFloatingStageAdapter.floatingBasePanelSize * 2)
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    runtime.floatingStage.setActive(true)
    defer {
      runtime.floatingStage.setActive(false)
      runtime.stop()
    }
    runtime.floatingStage.applyScale(2.0)
    let stageFrame = try XCTUnwrap(runtime.floatingStage.primaryActorScreenFrame)
    XCTAssertEqual(stageFrame.width, enlarged.width)
    XCTAssertEqual(stageFrame.height, enlarged.height)

    let window = CoreRect(x: 500, y: 200, width: 820, height: 600)
    let visibleCore = CoreRect(x: 0, y: 30, width: 1800, height: 960)
    let hidden = DesktopFloatingStageAdapter.sidePeekHiddenBehindOrigin(for: window, edge: .left, peekOriginY: 240, petScale: 2)
    let emerge = DesktopFloatingStageAdapter.sidePeekWalkOutDestination(for: window, edge: .left, peekOriginY: 240,
                                                                       screenVisibleFrame: visibleCore, petScale: 2)
    let halfPanel = DesktopFloatingStageAdapter.floatingBasePanelSize
    XCTAssertEqual(hidden.x + halfPanel, 500 + 172)
    XCTAssertEqual(emerge.x + halfPanel, 500 - 164)
    XCTAssertEqual(emerge.y, hidden.y)
  }

  func testPluggableLifecycleAndPersistence() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let registry = runtime.capabilityRegistry
    let module = runtime.reminderModule
    let window = BufferWindowController(settingsStore: runtime.settingsStore, themeController: runtime.themeController,
                                        capabilityRegistry: registry)
    let id = CapabilityModuleId.wellnessReminder
    XCTAssertEqual(registry.modules.map { $0.descriptor.id }, [CapabilityModuleId.bufferCharge, id, CapabilityModuleId.miniGame, CapabilityModuleId.aiChat])
    XCTAssertFalse(module.descriptor.defaultEnabled)
    XCTAssertTrue(runtime.settingsStore.settings.enabledModules.isEmpty)
    XCTAssertTrue(registry.allActiveTabs().isEmpty)
    XCTAssertEqual(runtime.scheduler.scheduledRuleCount, 0)
    window.selectInspectorTab("reminder")
    XCTAssertEqual(window.activeInspectorTab, "settings")

    registry.setModuleEnabled(id, enabled: true)
    XCTAssertEqual(registry.allActiveTabs().map(\.routeId), [PetHubRouteId.reminderDashboard])
    XCTAssertEqual(runtime.scheduler.scheduledRuleCount, 2)
    window.selectInspectorTab(PetHubRouteId.reminderDashboard)
    XCTAssertEqual(window.activeInspectorTab, "reminder")
    XCTAssertTrue(registry.isEnabled(id))
    XCTAssertFalse(module.followToFocusEnabled)
    module.followToFocusEnabled = true
    XCTAssertTrue(module.addParsedNaturalReminder(try XCTUnwrap(NaturalReminderParser.parse("15分钟后提醒我取外卖"))))
    XCTAssertEqual(runtime.scheduler.scheduledRuleCount, 3)

    registry.setModuleEnabled(id, enabled: false)
    XCTAssertEqual(window.activeInspectorTab, "settings")
    XCTAssertTrue(registry.allActiveTabs().isEmpty)
    XCTAssertEqual(runtime.scheduler.scheduledRuleCount, 0)
    XCTAssertFalse(module.isActive)
    registry.setModuleEnabled(id, enabled: true)
    XCTAssertTrue(module.followToFocusEnabled)
    XCTAssertEqual(module.rules.filter { !$0.isPreset }.map(\.title), ["取外卖"])
    XCTAssertEqual(runtime.scheduler.scheduledRuleCount, 3)
  }

  func testChatSchedulesLocallyWithoutEnablingTheModuleForTheUser() async throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let autonomy = runtime.autonomyController
    defer {
      runtime.floatingStage.setActive(false)
      runtime.stop()
    }
    let message = "15分钟后提醒我取外卖"
    let disabled = await autonomy.sendChatMessageToNaiwa(message)
    XCTAssertEqual(disabled?.usedRemoteModel, false)
    XCTAssertTrue(disabled?.suggestion.bubbleText?.contains("扩展模块") == true)
    XCTAssertFalse(runtime.reminderModule.isActive)
    XCTAssertEqual(runtime.scheduler.scheduledRuleCount, 0)

    runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.wellnessReminder, enabled: true)
    let active = await autonomy.sendChatMessageToNaiwa(message)
    XCTAssertEqual(active?.usedRemoteModel, false)
    XCTAssertTrue(active?.suggestion.bubbleText?.contains("「取外卖」") == true)
    XCTAssertEqual(autonomy.brainChatTurns.map(\.role), [.user, .naiwa, .user, .naiwa])
    XCTAssertEqual(autonomy.brainChatTurns.last?.text, active?.suggestion.bubbleText)
    let scheduled = try XCTUnwrap(runtime.reminderModule.rules.first { !$0.isPreset })
    XCTAssertEqual(scheduled.urgency, "strict")
    XCTAssertEqual(runtime.scheduler.scheduledRuleCount, 3)
  }

  func testSettingsAndReminderRenderAtBothWindowWidthsAndThemes() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    runtime.floatingStage.setActive(true)
    defer {
      runtime.floatingStage.setActive(false)
      runtime.stop()
    }
    let registry = runtime.capabilityRegistry
    let module = runtime.reminderModule
    let offlineProfile = try XCTUnwrap(BrainModelProfile.presets.first { $0.kind == .offlineRules })
    runtime.autonomyController.selectBrainProfile(offlineProfile.id)
    let window = BufferWindowController(
      settingsStore: runtime.settingsStore, themeController: runtime.themeController,
      autonomyController: runtime.autonomyController, capabilityRegistry: registry
    )
    defer { window.panel.close() }
    let snapshotPath = ProcessInfo.processInfo.environment["JAX_EXPERIENCE_SNAPSHOTS"]
    for (theme, prefix) in [("morning_cream", "light"), ("midnight_frog", "dark")] {
      runtime.settingsStore.update { $0.petPresentation.selectedThemeId = theme }
      registry.setModuleEnabled(module.descriptor.id, enabled: false)
      window.selectInspectorTab("settings")
      try verifySnapshot(window, name: "\(prefix)_settings", directory: snapshotPath)

      registry.setModuleEnabled(module.descriptor.id, enabled: true)
      runtime.scheduler.stepTick(dt: 678, hidIdleSeconds: 0)
      module.snapshotExpandedRuleId = "preset.water"
      window.selectInspectorTab("reminder")
      try verifySnapshot(window, name: "\(prefix)_reminder", directory: snapshotPath)

      if let snapshotPath {
        let url = URL(fileURLWithPath: snapshotPath).appendingPathComponent("\(prefix)_reminder_card.png")
        XCTAssertTrue(PetChoiceBubbleController.captureReminderFloatingSnapshotPNG(theme: runtime.themeController, to: url))
      }
    }
  }

  private func verifySnapshot(_ window: BufferWindowController, name: String, directory: String?) throws {
    for size in [ClayMetrics.windowDefaultSize, ClayMetrics.windowMinSize] {
      let image = try XCTUnwrap(window.renderContentSnapshot(size: size))
      XCTAssertEqual(image.width, Int(size.width * 2))
      XCTAssertEqual(image.height, Int(size.height * 2))
      if let directory {
        let suffix = size == ClayMetrics.windowDefaultSize ? "" : "_480"
        let url = URL(fileURLWithPath: directory).appendingPathComponent(name + suffix + ".png")
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
      }
    }
  }

  private func item(_ id: String, strict: Bool = false) -> ReminderDeliveryCoordinator.Item {
    .init(rule: .init(id: id, title: id, message: id, trigger: .interval(minutes: 30, activeUsageOnly: true),
                      urgency: strict ? "strict" : "gentle"))
  }

  private func step(_ coordinator: ReminderDeliveryCoordinator, _ state: ReminderArbitrationSnapshot,
                    _ offset: TimeInterval) -> ReminderDeliveryCoordinator.Action {
    coordinator.advance(state, at: now.addingTimeInterval(offset))
  }

  private func delivered(_ action: ReminderDeliveryCoordinator.Action, file: StaticString = #filePath,
                         line: UInt = #line) throws -> ReminderDeliveryCoordinator.Delivery {
    guard case .present(let batch) = action else {
      XCTFail("Expected delivery, received \(action)", file: file, line: line)
      throw CocoaError(.fileReadCorruptFile)
    }
    return batch
  }
}
