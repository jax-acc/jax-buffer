import Foundation
import PetCore
import XCTest

@MainActor
final class InteractionEngineTests: XCTestCase {
  func testLayer1RubRecognizerRejectsPassThroughJitterAndFastSwipeWhileDetectingDeliberateRub() {
    var rec = PetRubGestureRecognizer()
    var t: TimeInterval = 10.0

    // 1. Straight left-to-right pass-through across the pet silhouette -> 0 reversals -> NEVER triggers!
    for i in 0..<25 {
      let x = 40.0 + Double(i) * 4.5
      let out = rec.sampleHover(x: x, y: 100.0, insideBody: true, now: t)
      XCTAssertEqual(out, .none, "Casual pass-through must never trigger petRub")
      t += 1.0 / 30.0
    }

    // Leave silhouette past grace window (> 0.18s)
    t += 0.30
    XCTAssertEqual(rec.sampleHover(x: 200.0, y: 100.0, insideBody: false, now: t), .none)
    t += 0.25
    XCTAssertEqual(rec.sampleHover(x: 200.0, y: 100.0, insideBody: false, now: t), .none)

    // 2. Overshoot pullback (only 1 reversal) -> warms up at 1, NEVER triggers!
    let pullbackXs: [Double] = [70, 82, 95, 108, 94, 80]
    var sawWarm1 = false
    for x in pullbackXs {
      t += 0.04
      let out = rec.sampleHover(x: x, y: 100.0, insideBody: true, now: t)
      if out == .warmingUp(reversals: 1) { sawWarm1 = true }
      if case .triggered = out { XCTFail("1 reversal overshoot pullback must not trigger petRub") }
    }
    XCTAssertTrue(sawWarm1)

    // 3. Click + immediate post-click jitter within 0.45s -> suppressed cleanly!
    rec.notePointerClick(at: t)
    for x in [80.0, 105.0, 75.0, 105.0, 75.0, 105.0] {
      t += 0.04
      XCTAssertEqual(rec.sampleHover(x: x, y: 100.0, insideBody: true, now: t), .none)
    }

    // 4. Supersonic flick (> 1250 pt/s) -> resets & never triggers!
    t += 0.60
    for x in [40.0, 140.0, 40.0, 140.0, 40.0] {
      t += 0.02 // 5000 pt/s!
      if case .triggered = rec.sampleHover(x: x, y: 100.0, insideBody: true, now: t) {
        XCTFail("Supersonic flick across pet must not trigger gentle petRub")
      }
    }

    // 5. Micro-jitter (< 10pt leg travel) -> never triggers!
    t += 0.60
    for x in [95.0, 99.0, 95.0, 99.0, 95.0, 99.0, 95.0, 99.0] {
      t += 0.05
      if case .triggered = rec.sampleHover(x: x, y: 100.0, insideBody: true, now: t) {
        XCTFail("Micro hand jitter (<10pt legs) must not trigger petRub")
      }
    }

    // 6. Deliberate horizontal back-and-forth rub (2 clear reversals, legs >= 12pt, total >= 52pt, gentle ~350 pt/s) -> TRIGGERS cleanly!
    t += 0.60
    let rubXs: [Double] = [70, 84, 98, 112, 98, 84, 70, 84, 98, 112]
    var outcomes: [PetRubSampleOutcome] = []
    for x in rubXs {
      t += 0.04
      let out = rec.sampleHover(x: x, y: 100.0, insideBody: true, now: t)
      if out != .none { outcomes.append(out) }
    }
    XCTAssertTrue(outcomes.contains(.warmingUp(reversals: 1)), "1st reversal must emit physical warmup signifier before trigger")
    let didTrigger = outcomes.contains { if case .triggered(let rev, let travel) = $0 { return rev >= 2 && travel >= 52 } else { return false } }
    XCTAssertTrue(didTrigger, "Deliberate 2-reversal rub must trigger cleanly, got \(outcomes)")

    // 7. Immediate cooldown prevents re-trigger within 1.15s; vertical belly rub after cooldown triggers cleanly!
    var triggeredDuringCooldown = false
    for x in rubXs {
      t += 0.04
      if case .triggered = rec.sampleHover(x: x, y: 100.0, insideBody: true, now: t) {
        triggeredDuringCooldown = true
      }
    }
    XCTAssertFalse(triggeredDuringCooldown, "Cooldown must prevent rapid re-triggers")

    t += 1.25
    let verticalRubYs: [Double] = [60, 74, 88, 102, 88, 74, 60, 74, 88, 102]
    var verticalTriggered = false
    for y in verticalRubYs {
      t += 0.045
      if case .triggered(let rev, _) = rec.sampleHover(x: 98.0, y: y, insideBody: true, now: t), rev >= 2 {
        verticalTriggered = true
      }
    }
    XCTAssertTrue(verticalTriggered, "Deliberate vertical belly rubbing must also trigger petRub cleanly")

    // 8. Regression: Slow drift at 6 pt/s (0.2pt per 33ms tick) MUST be rejected by minSpeedPtPerSec (20 pt/s)!
    rec.resetAll()
    t = 100.0
    var driftX = 60.0
    for leg in 0..<6 {
      let step = (leg % 2 == 0) ? 0.2 : -0.2
      for _ in 0..<100 { // 20pt per leg at 6 pt/s!
        t += 1.0 / 30.0
        driftX += step
        if case .triggered = rec.sampleHover(x: driftX, y: 90.0, insideBody: true, now: t) {
          XCTFail("Ultra-slow 6 pt/s drift must be rejected by minSpeedPtPerSec")
        }
      }
    }

    // 9. Regression: Brief out-of-bounds edge graze (0.14s <= 0.18s grace) re-entering 42pt away MUST preserve stroke!
    rec.resetAll()
    t = 200.0
    let preGraze: [Double] = [70, 86, 102, 118, 102, 86, 70] // 1 reversal
    for x in preGraze {
      t += 0.04
      _ = rec.sampleHover(x: x, y: 100.0, insideBody: true, now: t)
    }
    // Graze outside silhouette for 0.14s (4 ticks at 30Hz)
    for _ in 0..<4 {
      t += 0.035
      XCTAssertEqual(rec.sampleHover(x: 50.0, y: 100.0, insideBody: false, now: t), .none)
    }
    // Re-enter 42pt right (`112`) after 0.14s -> true velocity = 42/0.14 = 300 pt/s -> continues cleanly to trigger!
    var triggeredAfterGraze = false
    for x in [112.0, 96.0, 80.0, 96.0, 112.0] {
      t += 0.04
      if case .triggered = rec.sampleHover(x: x, y: 100.0, insideBody: true, now: t) {
        triggeredAfterGraze = true
      }
    }
    XCTAssertTrue(triggeredAfterGraze, "Brief <=0.18s silhouette edge graze must preserve active rub stroke")

    // 10. Regression: Short 6pt initial entry right (<10pt) followed by 3 full 40pt rub legs MUST NOT lose the leftward stroke!
    rec.resetAll()
    t = 300.0
    let shortEntryThenRub: [Double] = [110, 116, 104, 92, 76, 92, 108, 118, 102, 86, 74, 90, 106]
    var shortEntryTriggered = false
    for x in shortEntryThenRub {
      t += 0.045
      if case .triggered = rec.sampleHover(x: x, y: 100.0, insideBody: true, now: t) {
        shortEntryTriggered = true
      }
    }
    XCTAssertTrue(shortEntryTriggered, "Short <10pt entry leg must not drop subsequent opposite full rub stroke")

    // 11. Regression: Pressed mouse button (dragging another window across pet) MUST NEVER trigger passive hover PetRub!
    rec.resetAll()
    t = 400.0
    for x in rubXs {
      t += 0.04
      XCTAssertEqual(rec.sampleHover(x: x, y: 100.0, insideBody: true, isMouseButtonPressed: true, now: t), .none)
    }
  }

  func testLayer2StimulusFieldContinuousDecayAndRisingEdgeConsumptionPreventBoundaryLoops() {
    var field = InteractionStimulusField()
    var nowMs: Int64 = 10_000

    // 1. Casual spaced pokes (1 poke every 1.5s for 20 pokes) NEVER peak agitation!
    for _ in 0..<20 {
      nowMs += 1_500
      let u = field.applyPoke(nowMs: nowMs)
      XCTAssertEqual(u.edgeEvent, .none, "Casual spaced pokes must never overflow into agitation peak")
      XCTAssertLessThan(u.snapshot.agitation, field.config.agitationPeakThreshold)
    }

    // Let decay cleanly to 0 over 60s
    nowMs += 60_000
    field.advance(to: nowMs)
    XCTAssertEqual(field.agitation, 0.0, accuracy: 0.05)

    // 2. 4 quick pokes / 2 double-clicks MUST NOT peak; deliberate 8 rapid pokes (`dt = 250ms`) cross peak on 8th poke -> atomic discharge & 3-min cooldown!
    for idx in 1...7 {
      nowMs += 250
      let u = field.applyPoke(nowMs: nowMs)
      XCTAssertEqual(u.edgeEvent, .none, "Poke #\(idx) should build agitation without peaking yet")
    }
    nowMs += 250
    let peakUpdate = field.applyPoke(nowMs: nowMs)
    if case .agitationPeaked(let peakVal) = peakUpdate.edgeEvent {
      XCTAssertGreaterThanOrEqual(peakVal, field.config.agitationPeakThreshold)
    } else {
      XCTFail("Expected .agitationPeaked on 8th rapid poke, got \(peakUpdate.edgeEvent)")
    }
    XCTAssertEqual(peakUpdate.snapshot.agitation, field.config.agitationDischargeFloor, accuracy: 0.01, "Peak must immediately discharge agitation")
    XCTAssertGreaterThanOrEqual(peakUpdate.snapshot.agitationCooldownRemainingMs, 179_000, "Agitation peak must arm a 3-minute cooldown")

    // 3. Spamming 20 more clicks right at the boundary emits ZERO additional peak edges!
    for _ in 0..<20 {
      nowMs += 200
      let spam = field.applyPoke(nowMs: nowMs)
      XCTAssertEqual(spam.edgeEvent, .none, "Boundary spam during cooldown must NEVER re-trigger agitation peak")
    }

    // 4. PetRub relieves agitation & ramps sootheWarmth -> 1st rub warms, 2nd rub melts & consumes!
    nowMs += 1_000
    let agBeforeRub = field.snapshot(at: nowMs).agitation
    let r1 = field.applyPetRub(reversals: 3, nowMs: nowMs)
    XCTAssertLessThan(r1.snapshot.agitation, agBeforeRub, "PetRub must relieve agitation")
    if case .warmthWarmed = r1.edgeEvent {
      // expected
    } else {
      XCTFail("1st rub should emit .warmthWarmed, got \(r1.edgeEvent)")
    }

    nowMs += 1_200
    let r2 = field.applyPetRub(reversals: 3, nowMs: nowMs)
    if case .warmthMelted = r2.edgeEvent {
      // expected
    } else {
      XCTFail("Sustained 2nd rub should emit .warmthMelted, got \(r2.edgeEvent)")
    }
    XCTAssertEqual(r2.snapshot.sootheWarmth, field.config.warmthDischargeFloor, accuracy: 0.01)

    // 3rd rub right after melt does NOT re-trigger melt during cooldown
    nowMs += 1_200
    let r3 = field.applyPetRub(reversals: 3, nowMs: nowMs)
    if case .warmthMelted = r3.edgeEvent {
      XCTFail("Melt cooldown must prevent repeated melt loops")
    }
  }

  func testLayer3StateMachineP0ToP3ArbitrationExitTail350msBufferAndStaleTokenSafety() {
    let sm = PetActionStateMachine()
    var nowMs: Int64 = 50_000
    sm.nowMsProvider = { nowMs }

    // 1. P3 Autonomous enters `walk.normal` with 1800ms enter clip -> `.entering`!
    let vWalk = sm.arbitrateTransition(
      PetStateTransitionRequest(targetIntent: "walk.normal", source: .autonomousFastBrain, reason: "test_walk"),
      hasAuthoredTransitionSegments: true,
      transitionDurationMs: 1_800,
      nowMs: nowMs
    )
    guard case .accept(let walkGen, _) = vWalk else {
      return XCTFail("Expected accept for P3 walk from resting, got \(vWalk)")
    }
    XCTAssertEqual(sm.phase, .entering(targetIntent: "walk.normal", remainingMs: 1_800))

    // During `.entering`: P2 poke degrades tactile-only; P3 autonomous rejected; P1 same-intent idempotent!
    nowMs += 300
    let pokeMidEnter = sm.handleDirectInput(.poke, nowMs: nowMs)
    if case .degradeTactileOnly = pokeMidEnter {} else { XCTFail("Poke during .entering must degrade, got \(pokeMidEnter)") }

    let autoMidEnter = sm.arbitrateTransition(
      PetStateTransitionRequest(targetIntent: "sit.ledge", source: .autonomousFastBrain, reason: "hijack"),
      nowMs: nowMs
    )
    if case .reject = autoMidEnter {} else { XCTFail("P3 must be rejected during .entering, got \(autoMidEnter)") }

    let sameMenu = sm.arbitrateTransition(
      PetStateTransitionRequest(targetIntent: "walk.normal", source: .explicitMenu, reason: "spam"),
      nowMs: nowMs
    )
    if case .degradeIdempotent = sameMenu {} else { XCTFail("Same-state manual trigger must be idempotent, got \(sameMenu)") }

    // Stale generation callback is ignored; matching generation completes `.entering` -> `.performing`!
    sm.reportEnterSegmentCompleted(generation: walkGen - 1, intentId: "walk.normal", nowMs: nowMs)
    XCTAssertEqual(sm.phase, .entering(targetIntent: "walk.normal", remainingMs: 1_800))
    sm.reportEnterSegmentCompleted(generation: walkGen, intentId: "walk.normal", nowMs: nowMs)
    XCTAssertEqual(sm.phase, .performing(intent: "walk.normal"))

    // 2. Exit transition (`2400ms`) -> early poke degrades, final <=350ms poke captures in SINGLE-SLOT buffer & auto-flushes!
    nowMs += 2_000
    let vExit = sm.arbitrateTransition(
      PetStateTransitionRequest(targetIntent: "idle.front", source: .autonomousTimer, reason: "walk_done", isNaturalCompletionReturn: true),
      hasAuthoredTransitionSegments: true,
      transitionDurationMs: 2_400,
      nowMs: nowMs
    )
    guard case .accept(let exitGen, _) = vExit else { return XCTFail("Expected exit accept") }
    XCTAssertEqual(sm.phase, .exiting(fromIntent: "walk.normal", targetIntent: "idle.front", remainingMs: 2_400))

    // Early exit (`remainingMs = 1500`): NOT buffered, degrades tactile-only
    sm.reportTransitionProgress(generation: exitGen, remainingMs: 1_500, nowMs: nowMs)
    nowMs += 200
    let earlyPoke = sm.handleDirectInput(.poke, nowMs: nowMs)
    if case .degradeTactileOnly = earlyPoke {} else { XCTFail("Early exit poke must degrade, got \(earlyPoke)") }
    XCTAssertNil(sm.bufferedExitInput)

    // Exit tail (`remainingMs = 310 <= 350`): captured into single-slot buffer!
    sm.reportTransitionProgress(generation: exitGen, remainingMs: 310, nowMs: nowMs)
    nowMs += 100
    let tailPoke = sm.handleDirectInput(.poke, nowMs: nowMs)
    if case .bufferedInExitTail(_, let rem, _) = tailPoke {
      XCTAssertEqual(rem, 310)
    } else {
      XCTFail("Poke within 350ms exit tail must buffer, got \(tailPoke)")
    }
    XCTAssertEqual(sm.bufferedExitInput?.input, .poke)

    // Second input in exit tail overwrites the single slot (never queues a replay storm!)
    sm.reportTransitionProgress(generation: exitGen, remainingMs: 120, nowMs: nowMs)
    nowMs += 190
    let tailRub = sm.handleDirectInput(.petRub(reversals: 3, totalTravelPt: 80), nowMs: nowMs)
    if case .bufferedInExitTail = tailRub {} else { XCTFail("Rub within 350ms exit tail must overwrite single slot") }
    XCTAssertEqual(sm.bufferedExitInput?.input, .petRub(reversals: 3, totalTravelPt: 80))

    // Exit finishes -> phase becomes `.resting` & returns the single buffered `.petRub`!
    nowMs += 120
    let flushed = sm.reportExitSegmentCompleted(generation: exitGen, targetIntent: "idle.front", nowMs: nowMs)
    XCTAssertEqual(sm.phase, .resting)
    XCTAssertEqual(flushed?.input, .petRub(reversals: 3, totalTravelPt: 80))
    XCTAssertNil(sm.bufferedExitInput)
    XCTAssertEqual(sm.bufferedInputFlushCount, 1)

    // 3. P0 Physical Lift preempts anything immediately, locks midair, rejects P1/P2/P3 until released!
    nowMs += 2_000
    let vP0 = sm.arbitrateTransition(
      PetStateTransitionRequest(targetIntent: "pickup.flail", source: .pickupLift, reason: "drag", locksMidair: true),
      nowMs: nowMs
    )
    if case .accept = vP0 {} else { XCTFail("P0 must always accept") }
    XCTAssertTrue(sm.phase.isMidairLocked)

    if case .suppress = sm.handleDirectInput(.poke, nowMs: nowMs) {} else { XCTFail("Poke during P0 midair must suppress") }
    if case .reject = sm.arbitrateTransition(PetStateTransitionRequest(targetIntent: "sleep.prone", source: .explicitMenu, reason: "menu"), nowMs: nowMs) {} else {
      XCTFail("P1 menu must reject during P0 midair")
    }

    _ = sm.releaseMidairLock(toIntent: "idle.front", hasExitSegments: false, exitDurationMs: 0, nowMs: nowMs)
    XCTAssertEqual(sm.phase, .resting)
  }

  func testLayer4PurePoolScriptsAxiom2SingleSourceQBEAndAllEightStates() {
    let reg = PetSceneScriptRegistry.adultNaiwaPurePool

    // 1. Axiom 2: QBE ONLY on sustained story-fork states (`emotion.grievance` & `sleep.prone`), NEVER on happy/laugh/idle/sit/walk/rain!
    for noQBE in ["idle.front", "emotion.happy", "emotion.laugh", "sit.ledge", "walk.normal", "action.rain_walk"] {
      XCTAssertNil(reg.script(for: noQBE).qbePolicy, "\(noQBE) must NOT spam QBE cards under Axiom 2")
    }
    for withQBE in ["emotion.grievance", "sleep.prone"] {
      let policy = reg.script(for: withQBE).qbePolicy
      XCTAssertNotNil(policy, "\(withQBE) must declare a sustained QBE policy")
      XCTAssertFalse(policy?.defaultTrajectoryHint.isEmpty ?? true, "\(withQBE) QBE must declare explicit defaultTrajectoryHint")
    }

    let sm = PetActionStateMachine(scriptRegistry: reg)
    var nowMs: Int64 = 100_000
    sm.nowMsProvider = { nowMs }

    // 2. Single-Source QBE Contract in `sleep.prone`:
    //    Poke opens `sleep.prone.peek` QBE; once QBE is open, repeated body pokes ONLY pulse the QBE card (ZERO hidden 2nd-click wake!)
    _ = sm.arbitrateTransition(PetStateTransitionRequest(targetIntent: "sleep.prone", source: .explicitMenu, reason: "test"), nowMs: nowMs)
    nowMs += 1_000
    let firstSleepPoke = sm.handleDirectInput(.poke, nowMs: nowMs)
    if case .openQBE(let policy, _, _) = firstSleepPoke {
      XCTAssertEqual(policy.sceneKey, "sleep.prone.peek")
      sm.reportQBEVisibilityChanged(sceneKey: policy.sceneKey)
    } else {
      XCTFail("Poke in sleep.prone must open QBE card, got \(firstSleepPoke)")
    }

    // Body pokes while QBE card is lit NEVER secretly wake -> strictly `.tactileAndPulseQBE`!
    for _ in 0..<4 {
      nowMs += 700
      let bodyClick = sm.handleDirectInput(.poke, nowMs: nowMs)
      if case .tactileAndPulseQBE(_, let key, _) = bodyClick {
        XCTAssertEqual(key, "sleep.prone.peek")
      } else {
        XCTFail("Body poke while QBE is active must only tactile+pulse card, got \(bodyClick)")
      }
      XCTAssertEqual(sm.currentIntent, "sleep.prone")
    }
    XCTAssertEqual(sm.qbeBodyRedirectCount, 4)

    // PetRub while sleeping NEVER wakes -> cozy sleep soothe!
    nowMs += 500
    let sleepRub = sm.handleDirectInput(.petRub(reversals: 3, totalTravelPt: 80), nowMs: nowMs)
    if case .tactileInPlace(_, let tone, _, _, _, let energyDelta, let moodDelta, _, _, let dismissesQBE, _) = sleepRub {
      XCTAssertEqual(tone, .thought)
      XCTAssertGreaterThan(energyDelta, 0)
      XCTAssertGreaterThan(moodDelta, 0)
      XCTAssertTrue(dismissesQBE, "Soothing rub while sleep QBE is open must authoritatively dismiss QBE in Layer 3")
      XCTAssertNil(sm.activeQBESceneKey)
    } else {
      XCTFail("PetRub during sleep.prone must soothe without waking, got \(sleepRub)")
    }

    // Re-open sleep QBE and click Explicit QBE `[catch_awake]` -> wakes cleanly!
    nowMs += 500
    _ = sm.handleDirectInput(.poke, nowMs: nowMs)
    sm.reportQBEVisibilityChanged(sceneKey: "sleep.prone.peek")
    nowMs += 500
    let wakeDir = sm.handleDirectInput(.explicitChoice(.quickBeatOption(sceneKey: "sleep.prone.peek", optionId: "catch_awake")), nowMs: nowMs)
    if case .transition(let out, let prio, _, _) = wakeDir {
      XCTAssertEqual(out.targetIntent, "idle.front")
      XCTAssertEqual(out.entryLine, "！！我没睡！")
      XCTAssertEqual(prio, .p1ExplicitUser)
    } else {
      XCTFail("QBE catch_awake must transition to idle.front, got \(wakeDir)")
    }

    // 3. `emotion.grievance`: QBE body redirect, bounded 2 repokes + 1 cap line + silent degrade, PetRub immediately forgives!
    _ = sm.arbitrateTransition(PetStateTransitionRequest(targetIntent: "emotion.grievance", source: .directPoke, reason: "test"), nowMs: nowMs)
    nowMs += 1_000
    sm.reportQBEVisibilityChanged(sceneKey: "emotion.grievance")
    if case .tactileAndPulseQBE(_, let key, _) = sm.handleDirectInput(.poke, nowMs: nowMs) {
      XCTAssertEqual(key, "emotion.grievance")
    } else {
      XCTFail("Poke during grievance QBE must redirect to card highlight")
    }
    sm.reportQBEVisibilityChanged(sceneKey: nil)

    // Without QBE: 2 bounded repokes -> 3rd cap line -> 4th silent tactile degrade
    nowMs += 1_200
    if case .tactileInPlace(_, _, _, let ext1, _, _, _, _, _, _, _) = sm.handleDirectInput(.poke, nowMs: nowMs) {
      XCTAssertEqual(ext1, 6)
    } else { XCTFail("Repoke 1 should extend") }
    nowMs += 1_200
    if case .tactileInPlace(_, _, _, let ext2, _, _, _, _, _, _, _) = sm.handleDirectInput(.poke, nowMs: nowMs) {
      XCTAssertEqual(ext2, 6)
    } else { XCTFail("Repoke 2 should extend") }
    nowMs += 1_200
    if case .tactileInPlace(_, _, let capLine, let ext3, _, _, _, _, _, _, _) = sm.handleDirectInput(.poke, nowMs: nowMs) {
      XCTAssertEqual(ext3, 0)
      XCTAssertTrue((capLine ?? "").contains("静音芒果球"))
    } else { XCTFail("Repoke 3 should emit final cap line") }
    nowMs += 1_200
    if case .degradeTactileOnly = sm.handleDirectInput(.poke, nowMs: nowMs) {} else { XCTFail("Repoke 4+ must degrade silently") }

    // PetRub in grievance immediately forgives with 4-minute agitation cooldown!
    nowMs += 1_200
    let forgiveDir = sm.handleDirectInput(.petRub(reversals: 3, totalTravelPt: 85), nowMs: nowMs)
    if case .transition(let out, _, _, _) = forgiveDir {
      XCTAssertEqual(out.targetIntent, "idle.front")
      XCTAssertGreaterThanOrEqual(out.moodDelta, 12)
      XCTAssertGreaterThanOrEqual(sm.stimulusField.snapshot(at: nowMs).agitationCooldownRemainingMs, 239_000)
    } else {
      XCTFail("PetRub in grievance must forgive to idle.front, got \(forgiveDir)")
    }

    // 3b. Regression: Spamming 8 rapid pokes during post-forgiveness 35s cooldown in `idle.front`
    //     MUST NEVER falsely warn "再戳一下我可真要委屈了…" and MUST respect idleBubbleThrottleMs!
    _ = sm.arbitrateTransition(PetStateTransitionRequest(targetIntent: "idle.front", source: .directPetRub, reason: "forgive"), nowMs: nowMs)
    var emittedDuringCooldownSpam = 0
    for _ in 0..<8 {
      nowMs += 150
      let dir = sm.handleDirectInput(.poke, nowMs: nowMs)
      if case .tactileInPlace(_, _, let line, _, _, _, _, _, let hint, _, _) = dir {
        XCTAssertNotEqual(hint, "grumpy", "Post-forgiveness cooldown must not falsely turn grumpy")
        if let line {
          XCTAssertFalse(line.contains("真要委屈"), "Must NEVER threaten grievance while grievance is on cooldown")
          emittedDuringCooldownSpam += 1
        }
      } else {
        XCTFail("Expected gentle tactile bounce during cooldown, got \(dir)")
      }
    }
    XCTAssertLessThanOrEqual(emittedDuringCooldownSpam, 2, "8 clicks in 1.2s must stay throttled by idleBubbleThrottleMs")

    // 4. `emotion.laugh`: trailing PetRub MUST NOT abort laugh — stays laughing with joyful spark reaction!
    _ = sm.arbitrateTransition(PetStateTransitionRequest(targetIntent: "emotion.laugh", source: .explicitMenu, reason: "test"), nowMs: nowMs)
    nowMs += 1_000
    if case .tactileInPlace(_, .spark, let line, _, _, _, let moodD, _, _, _, _) = sm.handleDirectInput(.petRub(reversals: 3, totalTravelPt: 75), nowMs: nowMs) {
      XCTAssertEqual(sm.currentIntent, "emotion.laugh", "Trailing PetRub must NEVER cut off emotion.laugh")
      XCTAssertGreaterThan(moodD, 0)
      XCTAssertFalse((line ?? "").isEmpty)
    } else {
      XCTFail("PetRub during laugh must respond in-place without aborting laugh")
    }

    // 4a. P3 autonomous writes MUST NEVER interrupt a performing one-shot (`emotion.laugh` / `action.rain_walk`)
    //     even when that one-shot was originally triggered by P3 itself!
    nowMs += 5_000
    _ = sm.arbitrateTransition(PetStateTransitionRequest(targetIntent: "idle.front", source: .oneShotNaturalReturn, reason: "done", isNaturalCompletionReturn: true), nowMs: nowMs)
    _ = sm.arbitrateTransition(PetStateTransitionRequest(targetIntent: "emotion.laugh", source: .autonomousFastBrain, reason: "auto_laugh"), nowMs: nowMs)
    nowMs += 3_000
    if case .reject = sm.arbitrateTransition(PetStateTransitionRequest(targetIntent: "walk.normal", source: .autonomousSlowBrain, reason: "stale_brain"), nowMs: nowMs) {
      // expected: one-shot laugh must finish completely!
    } else {
      XCTFail("P3 autonomous brain MUST NEVER interrupt an active one-shot laugh!")
    }
    // Natural completion return MUST still succeed cleanly!
    if case .accept = sm.arbitrateTransition(PetStateTransitionRequest(targetIntent: "idle.front", source: .oneShotNaturalReturn, reason: "laugh_finished", isNaturalCompletionReturn: true), nowMs: nowMs) {
      XCTAssertEqual(sm.phase, .resting)
    } else {
      XCTFail("Natural completion return from emotion.laugh must be accepted")
    }

    // 4b. Regression: Continuous rubbing from `idle.front` -> head-pet dodge -> ext 1 -> ext 2 -> Rub #4 melts into `emotion.laugh`!
    nowMs += 40_000
    sm.stimulusField.resetTransientPotentials(clearCooldowns: true, nowMs: nowMs)
    _ = sm.arbitrateTransition(PetStateTransitionRequest(targetIntent: "idle.front", source: .explicitMenu, reason: "reset"), nowMs: nowMs)
    if case .transition(let headOut, _, _, _) = sm.handleDirectInput(.petRub(reversals: 3, totalTravelPt: 80), nowMs: nowMs) {
      XCTAssertEqual(headOut.targetIntent, "emotion.happy")
      XCTAssertTrue(headOut.armsHeadPetChoreography)
      _ = sm.arbitrateTransition(PetStateTransitionRequest(targetIntent: "emotion.happy", source: .directPetRub, reason: headOut.reason), nowMs: nowMs)
    } else { XCTFail("1st rub in idle must enter head-pet") }
    nowMs += 1_200
    if case .extendChoreography(_, _, _, _, let idx1) = sm.handleDirectInput(.petRub(reversals: 3, totalTravelPt: 80), isInHeadPetChoreography: true, nowMs: nowMs) {
      XCTAssertEqual(idx1, 1)
    } else { XCTFail("2nd rub during head-pet must extend #1") }
    nowMs += 1_200
    if case .extendChoreography(_, _, _, _, let idx2) = sm.handleDirectInput(.petRub(reversals: 3, totalTravelPt: 80), isInHeadPetChoreography: true, nowMs: nowMs) {
      XCTAssertEqual(idx2, 2)
    } else { XCTFail("3rd rub during head-pet must extend #2 (melt line)") }
    nowMs += 1_200
    if case .transition(let laughOut, _, _, _) = sm.handleDirectInput(.petRub(reversals: 3, totalTravelPt: 80), isInHeadPetChoreography: true, nowMs: nowMs) {
      XCTAssertEqual(laughOut.targetIntent, "emotion.laugh", "4th continuous rub past head-pet extensions must burst into emotion.laugh!")
    } else { XCTFail("Continuous rubbing past head-pet extensions must escalate to emotion.laugh") }

    // 5. `sit.ledge`: sustained rapid pokes peak agitation IN PLACE without abandoning the window ledge!
    sm.stimulusField.resetTransientPotentials(clearCooldowns: true, nowMs: nowMs)
    _ = sm.arbitrateTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .explicitMenu, reason: "test"), nowMs: nowMs)
    nowMs += 1_000
    var sawSitPeak = false
    for _ in 0..<9 {
      nowMs += 250
      let dir = sm.handleDirectInput(.poke, nowMs: nowMs)
      if case .transition = dir {
        XCTFail("Poking in sit.ledge must NEVER transition off the window ledge")
      }
      if case .tactileInPlace(_, .spark, let line, _, _, _, _, _, _, _, _) = dir, (line ?? "").contains("滑下窗沿") {
        sawSitPeak = true
      }
    }
    XCTAssertTrue(sawSitPeak, "Rapid pokes in sit.ledge should hit in-place agitation spark line while staying seated")

    // 6. Regression: `reconcileSteadyPhaseAfterStageReset` clears stuck .exiting/.midairLocked/QBE & bumps generation,
    //    and P1 .feeding/.directChat in 350ms exit tail commit directly without being hijacked into .manualIntent!
    _ = sm.arbitrateTransition(
      PetStateTransitionRequest(targetIntent: "idle.front", source: .autonomousTimer, reason: "exit", isNaturalCompletionReturn: true),
      hasAuthoredTransitionSegments: true,
      transitionDurationMs: 250,
      nowMs: nowMs
    )
    if case .accept = sm.arbitrateTransition(
      PetStateTransitionRequest(targetIntent: "action.rain_walk", source: .feeding, reason: "chili"),
      nowMs: nowMs
    ) {
      // expected direct commit preserving feeding effects!
    } else {
      XCTFail("P1 .feeding must commit directly rather than being clobbered into generic .manualIntent")
    }
    _ = sm.arbitrateTransition(
      PetStateTransitionRequest(targetIntent: "pickup.flail", source: .pickupLift, reason: "drag", locksMidair: true),
      nowMs: nowMs
    )
    sm.reportQBEVisibilityChanged(sceneKey: "ghost")
    let prevGen = sm.transitionGeneration
    let reconciledGen = sm.reconcileSteadyPhaseAfterStageReset(currentIntent: "idle.front", nowMs: nowMs)
    XCTAssertEqual(reconciledGen, prevGen + 1)
    XCTAssertEqual(sm.phase, .resting)
    XCTAssertNil(sm.activeQBESceneKey)
    XCTAssertNil(sm.bufferedExitInput)
  }

  func testPeekEdgeDeclarativeScriptPokeRetractPetRubStayAndQBECaughtFork() {
    let sm = PetActionStateMachine()
    var nowMs: Int64 = 100_000

    let script = sm.scriptRegistry.script(for: "peek.edge")
    XCTAssertEqual(script.intentId, "peek.edge")
    XCTAssertNotNil(script.qbePolicy)
    XCTAssertEqual(script.qbePolicy?.sceneKey, "peek.edge.caught")

    // 1. Enter peek.edge
    _ = sm.arbitrateTransition(
      PetStateTransitionRequest(targetIntent: "peek.edge", source: .explicitMenu, reason: "test_peek"),
      nowMs: nowMs
    )
    nowMs += 1_000

    // 2. PetRub while peeking stays cleanly & extends hold (+6s) with deadpan-warm line
    let rubDir = sm.handleDirectInput(.petRub(reversals: 3, totalTravelPt: 80), nowMs: nowMs)
    if case .tactileInPlace(_, .speech, let line, let extSec, _, _, _, _, _, _, _) = rubDir {
      XCTAssertEqual(extSec, 6)
      XCTAssertFalse((line ?? "").isEmpty)
    } else {
      XCTFail("PetRub during peek.edge must return in-place hold extension, got \(rubDir)")
    }

    // 3. Hover-caught QBE option 1 (`allow_peek`) extends hold (+8s) without retracting
    nowMs += 500
    sm.reportQBEVisibilityChanged(sceneKey: "peek.edge.caught")
    let allowDir = sm.handleDirectInput(.explicitChoice(.quickBeatOption(sceneKey: "peek.edge.caught", optionId: "allow_peek")), nowMs: nowMs)
    if case .tactileInPlace(_, .speech, let line, let extSec, _, _, let moodD, let affD, _, _, _) = allowDir {
      XCTAssertEqual(extSec, 8)
      XCTAssertGreaterThan(moodD, 0)
      XCTAssertGreaterThan(affD, 0)
      XCTAssertTrue((line ?? "").contains("正大光明"))
    } else {
      XCTFail("QBE allow_peek must stay & extend hold, got \(allowDir)")
    }

    // 4. Hover-caught QBE option 2 (`shoo_away`) immediately retracts to idle.front with recent_peek cooldown
    nowMs += 500
    sm.reportQBEVisibilityChanged(sceneKey: "peek.edge.caught")
    let shooDir = sm.handleDirectInput(.explicitChoice(.quickBeatOption(sceneKey: "peek.edge.caught", optionId: "shoo_away")), nowMs: nowMs)
    if case .transition(let outcome, _, _, _) = shooDir {
      XCTAssertEqual(outcome.targetIntent, "idle.front")
      XCTAssertEqual(outcome.workingMemoryKind, "recent_peek")
    } else {
      XCTFail("QBE shoo_away must retract immediately to idle.front, got \(shooDir)")
    }

    // 5. Direct left-click Poke during peek.edge performs 0ms caught-red-handed retract to idle.front
    nowMs += 1_000
    _ = sm.arbitrateTransition(
      PetStateTransitionRequest(targetIntent: "peek.edge", source: .explicitMenu, reason: "test_peek_2"),
      nowMs: nowMs
    )
    nowMs += 1_000
    let pokeDir = sm.handleDirectInput(.poke, nowMs: nowMs)
    if case .transition(let outcome, _, _, _) = pokeDir {
      XCTAssertEqual(outcome.targetIntent, "idle.front")
      XCTAssertEqual(outcome.bubbleTone, .spark)
      XCTAssertEqual(outcome.workingMemoryKind, "recent_peek")
    } else {
      XCTFail("Poke during peek.edge must trigger instant caught retract to idle.front, got \(pokeDir)")
    }
  }
}
