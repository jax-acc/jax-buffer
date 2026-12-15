import Foundation
import PetCore
import XCTest

@MainActor
final class DigitalHumanFoundationTests: XCTestCase {
  func testHomeostaticAffectEvolutionRapidPokeAndManualOverride() {
    let affect = HomeostaticAffectAdapter(
      initialState: AffectState(energy: 80, mood: 72, boredom: 30, affection: 55)
    )
    let world = WorldState(frontmostAppName: "Cursor", appCategory: .coding, userPresence: .active, dayPhase: .afternoon)

    // Stepping while idle increases boredom and preserves/recovers energy
    var state = affect.currentState
    for sec in 1...40 {
      state = affect.step(dt: 1.0, world: world, currentIntent: "idle.front", focusProtected: false, nowMs: Int64(sec * 1000))
    }
    XCTAssertGreaterThan(state.boredom, 50)
    XCTAssertGreaterThanOrEqual(state.energy, 80)

    // Patrol dramatically reduces boredom
    let beforePatrolBoredom = state.boredom
    state = affect.step(dt: 5.0, world: world, currentIntent: "walk.strut", focusProtected: false, nowMs: 45_000)
    XCTAssertLessThan(state.boredom, beforePatrolBoredom)

    // Rapid pokes (>=3) trigger annoyed emotion & mood dip
    state = affect.apply(event: .singleTap(rapidCount: 4), world: world, nowMs: 46_000)
    XCTAssertEqual(state.emotion, .annoyed)
    XCTAssertTrue(state.innerMonologue.contains("4"))

    // Live sandbox slider override updates drive & derived emotion immediately
    state = affect.setDrive(.boredom, to: 88, world: world, nowMs: 47_000)
    XCTAssertEqual(state.boredom, 88, accuracy: 0.01)
    XCTAssertEqual(state.emotion, .restless)
  }

  func testLayeredMemoryWorkingTTLAndProfilePersistence() {
    let store = PetStateStore(persistence: InMemoryProfilePersistence())
    let memory = LayeredMemoryStore(stateStore: store)

    let c1 = memory.recordPoke(nowMs: 1_000)
    let c2 = memory.recordPoke(nowMs: 2_500)
    let c3 = memory.recordPoke(nowMs: 4_000)
    XCTAssertEqual(c1, 1)
    XCTAssertEqual(c2, 2)
    XCTAssertEqual(c3, 3)

    let snapActive = memory.snapshot(nowMs: 5_000)
    XCTAssertEqual(snapActive.rapidPokeCount, 3)
    XCTAssertTrue(snapActive.hasActiveKind("rapid_poke"))
    XCTAssertEqual(snapActive.episodic.tapCount, 3)
    XCTAssertEqual(store.profile.metrics["lifetime_interactions"], 3)

    // Edge-trigger consumption immediately clears sliding poke timestamps (and optional working tag)
    memory.consumeRecentPokes(clearWorkingTag: true)
    let snapConsumed = memory.snapshot(nowMs: 5_100)
    XCTAssertEqual(snapConsumed.rapidPokeCount, 0)
    XCTAssertFalse(snapConsumed.hasActiveKind("rapid_poke"))

    // After 25s, working memory expires cleanly
    let snapExpired = memory.snapshot(nowMs: 30_000)
    XCTAssertEqual(snapExpired.rapidPokeCount, 0)
    XCTAssertFalse(snapExpired.hasActiveKind("rapid_poke"))
  }

  func testUtilityAICognitionScoresAndHotSwapToQuietGuard() {
    let registry = DigitalHumanAdapterRegistry()
    let world = WorldState(frontmostAppName: "Cursor", appCategory: .coding, userPresence: .active, dayPhase: .afternoon)

    // 1. High boredom + healthy energy -> Utility AI chooses Pure-Pool `walk.normal` (60fps 3/4 stroll) with transparent factor breakdown
    let restlessAffect = AffectState(energy: 85, mood: 70, boredom: 86, affection: 60)
    let ctxRestless = CognitionContext(
      world: world,
      affect: restlessAffect,
      memory: MemorySnapshot(),
      initiativeLevel: .balanced,
      focusProtected: false,
      allowPatrol: true,
      allowDance: true,
      nowMs: 10_000
    )
    let d1 = registry.activeCognitionAdapter.evaluate(context: ctxRestless)
    XCTAssertFalse(d1.wasBlocked)
    XCTAssertEqual(d1.chosenAction?.actionId, "walk.normal")
    XCTAssertFalse(d1.chosenAction?.factors.isEmpty ?? true)
    XCTAssertGreaterThanOrEqual(d1.candidates.count, 6)

    // 2. User just returned + high mood -> Utility AI chooses Pure-Pool `emotion.laugh` welcome celebration!
    let memoryReturned = LayeredMemoryStore()
    memoryReturned.recordWorking(kind: "user_returned", title: "主人刚回来", detail: "离开 10 分钟", ttlSeconds: 30, nowMs: 10_000)
    let happyAffect = AffectState(energy: 85, mood: 92, boredom: 20, affection: 75)
    let ctxReturned = CognitionContext(
      world: WorldState(frontmostAppName: "Cursor", appCategory: .coding, userPresence: .justReturned),
      affect: happyAffect,
      memory: memoryReturned.snapshot(nowMs: 11_000),
      initiativeLevel: .balanced,
      focusProtected: false,
      allowPatrol: true,
      allowDance: true,
      nowMs: 11_000
    )
    let d2 = registry.activeCognitionAdapter.evaluate(context: ctxReturned)
    XCTAssertEqual(d2.chosenAction?.actionId, "emotion.laugh")

    // 2b. High mood + calm-moderate boredom -> Utility AI organically picks 60fps `walk.strut` proud patrol!
    let proudAffect = AffectState(energy: 80, mood: 86, boredom: 32, affection: 70)
    let ctxProud = CognitionContext(
      world: WorldState(frontmostAppName: "Cursor", appCategory: .coding, userPresence: .active),
      affect: proudAffect,
      memory: MemorySnapshot(),
      initiativeLevel: .balanced,
      focusProtected: false,
      allowPatrol: true,
      allowDance: true,
      nowMs: 11_200
    )
    XCTAssertEqual(registry.activeCognitionAdapter.evaluate(context: ctxProud).chosenAction?.actionId, "walk.strut")

    // 2c. High mood + higher boredom in safe zone -> Utility AI organically picks 60fps `dance.hip` deadpan hip-bump!
    let danceAffect = AffectState(energy: 80, mood: 88, boredom: 56, affection: 72)
    let ctxDance = CognitionContext(
      world: WorldState(frontmostAppName: "Cursor", appCategory: .coding, userPresence: .active),
      affect: danceAffect,
      memory: MemorySnapshot(),
      initiativeLevel: .balanced,
      focusProtected: false,
      allowPatrol: true,
      allowDance: true,
      nowMs: 11_400
    )
    XCTAssertEqual(registry.activeCognitionAdapter.evaluate(context: ctxDance).chosenAction?.actionId, "dance.hip")

    // 3. Hot-swap to QuietGuard brain -> immediately favors idle.front on the exact same restless state!
    registry.swapCognitionAdapter(to: "cognition.system1.quiet_guard", nowMs: 12_000)
    let d3 = registry.activeCognitionAdapter.evaluate(context: ctxRestless)
    XCTAssertEqual(d3.adapterId, "cognition.system1.quiet_guard")
    XCTAssertEqual(d3.chosenAction?.actionId, "idle.front")
    XCTAssertEqual(registry.observability.traces.first?.category, .adapter)

    // 4. Focus protection blocks autonomous non-idle actions cleanly
    let ctxFocused = CognitionContext(
      world: WorldState(frontmostAppName: "Keynote", appCategory: .meeting, isFullscreenOrMeeting: true),
      affect: restlessAffect,
      memory: MemorySnapshot(),
      initiativeLevel: .balanced,
      focusProtected: true,
      focusBlockReason: "全屏专注保护（Keynote）",
      nowMs: 13_000
    )
    let d4 = registry.activeCognitionAdapter.evaluate(context: ctxFocused)
    XCTAssertTrue(d4.wasBlocked)
    XCTAssertEqual(d4.blockReason, "全屏专注保护（Keynote）")
  }

  func testWindowTopEdgeAnchorFootContactRidingAndGracefulFallbacks() {
    let adapter = WindowTopEdgeAnchorAdapter()
    let screenVF = CoreRect(x: 0, y: 0, width: 1440, height: 875)
    let panel = CoreRect(x: 1100, y: 28, width: 196, height: 196)
    let footLocalY = 17.28

    // 1. Valid foreground window -> exact foot seat on topEdgeY - footLocalY - 1.5
    let win1 = WindowGeometrySnapshot(
      windowNumber: 42,
      ownerPID: 1001,
      ownerName: "Cursor",
      bundleId: "com.todesktop.230313mzl4w4u92",
      frame: CoreRect(x: 180, y: 120, width: 960, height: 600), // topEdgeY = 720, headroom = 155 >= 94
      screenVisibleFrame: screenVF
    )
    let world1 = WorldState(
      frontmostAppName: "Cursor",
      frontmostWindow: win1,
      sensorEnabledFlags: [WindowTopEdgeAnchorAdapter.geometrySensorId: true]
    )
    let r1 = adapter.resolve(context: SpatialAnchorContext(
      currentPanelFrame: panel,
      screenVisibleFrame: screenVF,
      footLocalY: footLocalY,
      world: world1
    ))
    XCTAssertTrue(r1.isPerchedOnWindow)
    XCTAssertEqual(r1.perchedWindowName, "Cursor")
    XCTAssertEqual(r1.targetOrigin?.y ?? -1, round(720 - footLocalY - 1.5), accuracy: 0.5)
    XCTAssertGreaterThan(r1.patrolMaxX, r1.patrolMinX + 400)

    // 2. Dragging the external window +60pt right and -30pt down -> pet rides along preserving relative X!
    let perchedPanel = CoreRect(x: r1.targetOrigin!.x, y: r1.targetOrigin!.y, width: 196, height: 196)
    let win1Moved = WindowGeometrySnapshot(
      windowNumber: 42,
      ownerPID: 1001,
      ownerName: "Cursor",
      bundleId: "com.todesktop.230313mzl4w4u92",
      frame: CoreRect(x: 240, y: 90, width: 960, height: 600), // dx=+60, topEdgeY=690
      screenVisibleFrame: screenVF
    )
    let world1Moved = WorldState(
      frontmostAppName: "Cursor",
      frontmostWindow: win1Moved,
      sensorEnabledFlags: [WindowTopEdgeAnchorAdapter.geometrySensorId: true]
    )
    let r2 = adapter.resolve(context: SpatialAnchorContext(
      currentPanelFrame: perchedPanel,
      screenVisibleFrame: screenVF,
      footLocalY: footLocalY,
      world: world1Moved
    ))
    XCTAssertTrue(r2.isPerchedOnWindow)
    XCTAssertEqual(r2.targetOrigin?.x ?? -1, perchedPanel.x + 60, accuracy: 1.0)
    XCTAssertEqual(r2.targetOrigin?.y ?? -1, round(690 - footLocalY - 1.5), accuracy: 0.5)

    // 3. Disabling WindowGeometrySensor -> degrades cleanly with readable fallbackReason!
    let worldNoSensor = WorldState(
      frontmostAppName: "Cursor",
      frontmostWindow: win1Moved,
      sensorEnabledFlags: [WindowTopEdgeAnchorAdapter.geometrySensorId: false]
    )
    let r3 = adapter.resolve(context: SpatialAnchorContext(
      currentPanelFrame: perchedPanel,
      screenVisibleFrame: screenVF,
      footLocalY: footLocalY,
      world: worldNoSensor
    ))
    XCTAssertFalse(r3.isPerchedOnWindow)
    XCTAssertEqual(adapter.health, .degraded)
    XCTAssertTrue(r3.fallbackReason?.contains("传感器已关闭") == true)

    // 4. Window hugging top menu bar (headroom = 20pt < required) -> rejects gracefully!
    let winTooHigh = WindowGeometrySnapshot(
      windowNumber: 99,
      ownerPID: 1002,
      ownerName: "Chrome",
      bundleId: "com.google.Chrome",
      frame: CoreRect(x: 100, y: 155, width: 1000, height: 700), // topEdgeY = 855, headroom = 20pt
      screenVisibleFrame: screenVF
    )
    let r4 = adapter.resolve(context: SpatialAnchorContext(
      currentPanelFrame: panel,
      screenVisibleFrame: screenVF,
      footLocalY: footLocalY,
      world: WorldState(frontmostAppName: "Chrome", frontmostWindow: winTooHigh, sensorEnabledFlags: [WindowTopEdgeAnchorAdapter.geometrySensorId: true])
    ))
    XCTAssertFalse(r4.isPerchedOnWindow)
    XCTAssertTrue(r4.fallbackReason?.contains("菜单栏") == true)

    // 5. Detach cooldown prevents immediate re-perch after user drags Naiwa off window!
    let r5 = adapter.resolve(context: SpatialAnchorContext(
      currentPanelFrame: panel,
      screenVisibleFrame: screenVF,
      footLocalY: footLocalY,
      world: world1,
      detachCooldownRemainingSeconds: 18
    ))
    XCTAssertFalse(r5.isPerchedOnWindow)
    XCTAssertTrue(r5.fallbackReason?.contains("冷却") == true)
  }

  func testParabolicJumpPlanArcSamplingHeadroomClampAndSmoothSlideHotSwap() throws {
    let registry = DigitalHumanAdapterRegistry()
    let vf = CoreRect(x: 0, y: 0, width: 1440, height: 875)
    let from = CorePoint(x: 1120, y: 28)
    let to = CorePoint(x: 620, y: 620)
    let cfg = LocomotionConfig(style: .parabolicJump, arcTier: .standard, landingDustEnabled: true)

    let plan = try XCTUnwrap(registry.activeLocomotionAdapter.planMove(
      from: from, to: to, panelSize: 196, screenVisibleFrame: vf, config: cfg, nowMs: 1_000
    ))
    XCTAssertGreaterThanOrEqual(plan.anticipationSeconds, 0.09)
    XCTAssertLessThanOrEqual(plan.anticipationSeconds, 0.16)
    XCTAssertGreaterThan(plan.arcPeakY, max(from.y, to.y))
    XCTAssertLessThanOrEqual(plan.arcPeakY, vf.y + vf.height - 196 * 0.78 + 0.5)
    // True constant-gravity Newtonian asymmetry: jumping UP spends strictly longer ascending than descending!
    XCTAssertGreaterThan(plan.ascentSeconds, plan.descentSeconds * 1.5, "Upward jump must spend longer ascending than descending under constant gravity")

    // Exact physical apex occurs at t = anticipation + ascentSeconds (where vy == 0 and y == arcPeakY!)
    let sApex = plan.sample(at: plan.anticipationSeconds + plan.ascentSeconds)
    XCTAssertEqual(sApex.phase, .airborne)
    XCTAssertEqual(sApex.origin.y, plan.arcPeakY, accuracy: 0.5)
    XCTAssertEqual(sApex.velocityY, 0.0, accuracy: 2.0)
    XCTAssertLessThan(sApex.shadowOpacity, 0.15)

    // Downward jump exhibits the opposite physical asymmetry (short launch hop + longer accelerating plunge)
    let downPlan = try XCTUnwrap(registry.activeLocomotionAdapter.planMove(
      from: to, to: from, panelSize: 196, screenVisibleFrame: vf, config: cfg, nowMs: 1_200
    ))
    XCTAssertGreaterThan(downPlan.descentSeconds, downPlan.ascentSeconds * 1.5, "Downward jump must accelerate longer on descent than ascent")
    XCTAssertGreaterThan(downPlan.impactSpeedY, plan.impactSpeedY, "Dropping from high ledge must hit with higher vertical impact velocity")

    // Wide cross-screen horizontal jump splits into a 2-hop frog bound sequence
    let multiHops = ParabolicJumpLocomotionAdapter.splitMultiHopTargets(
      from: CorePoint(x: 120, y: 28),
      to: CorePoint(x: 1240, y: 40)
    )
    XCTAssertEqual(multiHops.count, 2, "Wide flat cross-screen jump (>780pt) should split into 2 athletic frog hops")

    // Anticipation crouches in place (scaleX > 1, scaleY < 1)
    let sAnticipate = plan.sample(at: 0.08)
    XCTAssertEqual(sAnticipate.phase, .anticipation)
    XCTAssertEqual(sAnticipate.origin, from)
    XCTAssertGreaterThan(sAnticipate.scaleX, 1.05)
    XCTAssertLessThan(sAnticipate.scaleY, 0.95)

    // Mid-flight rises above both endpoints with faded contact shadow
    let sMid = plan.sample(at: plan.anticipationSeconds + plan.flightSeconds * 0.5)
    XCTAssertEqual(sMid.phase, .airborne)
    XCTAssertGreaterThan(sMid.origin.y, max(from.y, to.y))
    XCTAssertLessThan(sMid.shadowOpacity, 0.15)

    // Landing snaps cleanly to exact target
    let sLanded = plan.sample(at: plan.totalSeconds + 0.02)
    XCTAssertEqual(sLanded.phase, .landed)
    XCTAssertEqual(sLanded.origin, to)
    XCTAssertEqual(sLanded.shadowOpacity, 1.0, accuracy: 0.01)

    // Tiny micro-move (<16pt) does NOT jump (avoids window-drag jitter jumps)
    XCTAssertNil(registry.activeLocomotionAdapter.planMove(
      from: from, to: CorePoint(x: from.x + 8, y: from.y + 4),
      panelSize: 196, screenVisibleFrame: vf, config: cfg, nowMs: 2_000
    ))

    // Hot-swap to SmoothSlide -> returns nil & logs adapter trace
    registry.swapLocomotionStyle(to: .smoothSlide, nowMs: 3_000)
    XCTAssertEqual(registry.activeLocomotionStyle, .smoothSlide)
    XCTAssertNil(registry.activeLocomotionAdapter.planMove(
      from: from, to: to, panelSize: 196, screenVisibleFrame: vf, config: cfg, nowMs: 3_500
    ))
    XCTAssertEqual(registry.observability.traces.first?.category, .adapter)
  }

  func testFiveDriveFeedingTasteMemoryPickyOverfullSpicyDanceAndBegFoodUtility() {
    let registry = DigitalHumanAdapterRegistry()
    let world = WorldState(frontmostAppName: "Cursor", appCategory: .coding, userPresence: .active, dayPhase: .afternoon)

    // 1. Low satiety (15) -> Utility AI elects `beg.food` cleanly when feeding is enabled
    let hungryAffect = AffectState(energy: 75, satiety: 15, mood: 68, boredom: 30, affection: 60)
    let dHungry = registry.activeCognitionAdapter.evaluate(context: CognitionContext(
      world: world,
      affect: hungryAffect,
      memory: MemorySnapshot(),
      initiativeLevel: .balanced,
      focusProtected: false,
      feedingEnabled: true,
      nowMs: 1_000
    ))
    XCTAssertEqual(dHungry.chosenAction?.actionId, "beg.food")

    // Disabling feeding blocks `beg.food` and zeroes satiety drain
    registry.setFeedingEnabled(false, nowMs: 2_000)
    XCTAssertEqual(registry.feedingAdapter.satietyDrainPerSecond(currentIntent: "walk.strut", focusProtected: false), 0.0)
    let dDisabled = registry.activeCognitionAdapter.evaluate(context: CognitionContext(
      world: world,
      affect: hungryAffect,
      memory: MemorySnapshot(),
      initiativeLevel: .balanced,
      focusProtected: false,
      feedingEnabled: false,
      nowMs: 2_500
    ))
    XCTAssertNotEqual(dDisabled.chosenAction?.actionId, "beg.food")
    registry.setFeedingEnabled(true, nowMs: 3_000)

    // 2. Feeding oatBiscuit 3x in a row triggers picky repeat on 3rd feed
    var affect = AffectState(energy: 70, satiety: 20, mood: 65, boredom: 35, affection: 55)
    let f1 = registry.feedingAdapter.feed(.oatBiscuit, currentAffect: affect, nowMs: 4_000)
    XCTAssertTrue(f1.accepted)
    XCTAssertFalse(f1.isPickyRepeat)
    affect.satiety += f1.satietyDelta // 46

    let f2 = registry.feedingAdapter.feed(.oatBiscuit, currentAffect: affect, nowMs: 5_000)
    XCTAssertTrue(f2.accepted)
    XCTAssertFalse(f2.isPickyRepeat)
    affect.satiety = 60 // room for 3rd feed

    let f3 = registry.feedingAdapter.feed(.oatBiscuit, currentAffect: affect, nowMs: 6_000)
    XCTAssertTrue(f3.accepted)
    XCTAssertTrue(f3.isPickyRepeat)
    XCTAssertLessThan(f3.moodDelta, 0)

    // 3. Mystery chili triggers spicy dance egg!
    affect.satiety = 55
    let chili = registry.feedingAdapter.feed(.mysteryChili, currentAffect: affect, nowMs: 7_000)
    XCTAssertTrue(chili.accepted)
    XCTAssertTrue(chili.triggersSpicyDance)
    XCTAssertFalse(chili.isPickyRepeat)

    // 4. Overfull guard rejects when satiety >= 92
    affect.satiety = 95
    let full = registry.feedingAdapter.feed(.creamCandy, currentAffect: affect, nowMs: 8_000)
    XCTAssertFalse(full.accepted)
    XCTAssertTrue(full.isTooFull)
  }
}
