import Foundation
import PetCore
import XCTest

final class PlaybackContractAndSolverTests: XCTestCase {
  private func id(_ suffix: UInt8) -> UUID {
    UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, suffix))
  }

  private func ticket(
    request: UInt8 = 1, performance: UInt8 = 2, ordinal: Int = 0, mount: UInt64 = 3,
    sequence: UInt64 = 0, asset: UInt64 = 4, dependency: UInt64 = 5, variant: String? = "A",
    pose: UInt64 = 6, owner: UInt8 = 7, intent: String = "plugin.buffer.swallow",
    kind: PlaybackSegmentKind = .body
  ) -> PlaybackIdentity {
    PlaybackIdentity(
      requestID: id(request), performanceID: id(performance), segmentOrdinal: ordinal,
      mountGeneration: mount, frameRequestSequence: sequence, assetRevision: asset,
      dependentAssetRevision: dependency, variantIdentity: variant, poseRevision: pose,
      ownerActivationID: id(owner), resolvedIntent: intent, segmentKind: kind
    )
  }

  private typealias Session = PlaybackSessionStateMachine
  private typealias Timeline = PlaybackTimelineEvaluator

  private func start(_ session: inout Session) throws {
    let first = try XCTUnwrap(session.accept(atMs: 100))
    XCTAssertTrue(session.markImageReady(first))
    XCTAssertTrue(session.commit(first))
    XCTAssertTrue(session.beginPlaying(for: first.identity))
  }

  // R2-01 — Newer decode wins within a segment, even if the old completion arrives last.
  func testR2_01OutOfOrderDecodeCannotRewind() throws {
    var session = Session(identity: ticket(sequence: 11), frameCount: 41, durationMs: 700)
    try start(&session)
    let older = try XCTUnwrap(session.requestFrame(38))
    let newer = try XCTUnwrap(session.requestFrame(39))
    XCTAssertEqual(older.identity.frameRequestSequence, 12)
    XCTAssertEqual(newer.identity.frameRequestSequence, 13)
    XCTAssertTrue(session.canCommit(older))
    XCTAssertTrue(session.commit(newer))
    XCTAssertFalse(session.canCommit(older))
    XCTAssertFalse(session.commit(older))
    XCTAssertFalse(session.commit(newer))
    XCTAssertFalse(session.fail(older))
    XCTAssertNil(session.requestFrame(38))
    XCTAssertNil(session.requestFrame(41))
    XCTAssertEqual(session.committedBodyFrame, 39)
    XCTAssertEqual(session.committedFrame, newer)
    XCTAssertEqual(session.stage, .playing)

    var exhausted = Session(identity: ticket(sequence: .max), frameCount: 2, durationMs: 32)
    try start(&exhausted)
    XCTAssertNil(exhausted.requestFrame(1))
  }

  func testEveryDeliveryOrderOfFourInFlightFramesCommitsOnlyNewHighWaterMarks() throws {
    var baseline = Session(identity: ticket(), frameCount: 5, durationMs: 84)
    try start(&baseline)
    let frames = try (1...4).map { index in try XCTUnwrap(baseline.requestFrame(index)) }
    var permutations = 0
    func deliver(_ session: Session, pending: [PlaybackFrameRequest], latest: Int) {
      if pending.isEmpty {
        XCTAssertEqual(session.stage, .finalFrameCommitted)
        XCTAssertEqual(session.committedBodyFrame, 4)
        permutations += 1
        return
      }
      for index in pending.indices {
        var branch = session, rest = pending
        let request = rest.remove(at: index)
        XCTAssertEqual(branch.commit(request), request.frameIndex > latest)
        let expected = max(request.frameIndex, latest)
        XCTAssertEqual(branch.committedBodyFrame, expected)
        deliver(branch, pending: rest, latest: expected)
      }
    }
    deliver(baseline, pending: frames, latest: 0)
    XCTAssertEqual(permutations, 24)
  }

  // R2-02 — The same clip and sequence in two body segments must not alias.
  func testR2_02DuplicateClipRequiresNewOrdinalAndCannotEndPerformance() throws {
    var session = Session(identity: ticket(), frameCount: 2, durationMs: 34, isLastSegment: false)
    try start(&session)
    let old = try XCTUnwrap(session.requestFrame(1))
    let next = Session(identity: ticket(ordinal: 1), frameCount: 2, durationMs: 34)
    XCTAssertFalse(session.advance(to: next))
    XCTAssertTrue(session.commit(old))
    XCTAssertEqual(session.stage, .finalFrameCommitted)
    XCTAssertFalse(session.complete(for: old.identity))
    XCTAssertFalse(session.advance(to: Session(identity: ticket(), frameCount: 2, durationMs: 34)))
    XCTAssertFalse(session.advance(to: Session(identity: ticket(ordinal: 1, mount: 4), frameCount: 2, durationMs: 34)))
    XCTAssertTrue(session.advance(to: next))
    try start(&session)
    let fresh = try XCTUnwrap(session.requestFrame(1))
    XCTAssertEqual(fresh.identity.frameRequestSequence, old.identity.frameRequestSequence)
    XCTAssertFalse(session.commit(old))
    XCTAssertFalse(session.cancel(for: old.identity))
    XCTAssertTrue(session.commit(fresh))
    XCTAssertFalse(session.complete(for: old.identity))
    XCTAssertTrue(session.complete(for: fresh.identity))
    XCTAssertFalse(session.complete(for: fresh.identity))
  }

  // R2-03 — A pending replacement freezes both the new clock and all old callbacks.
  func testR2_03PendingHoldsClockAndRejectsOldEnd() throws {
    var session = Session(identity: ticket(), frameCount: 1, durationMs: 17)
    try start(&session)
    let previous = try XCTUnwrap(session.committedFrame)
    session = Session(identity: ticket(performance: 9, kind: .transition), frameCount: 30,
                      durationMs: 500, queuedTransitionMs: 120)
    XCTAssertEqual(session.stage, .requested)
    XCTAssertFalse(session.hasAcceptedOrPlayingOneShot)
    let first = try XCTUnwrap(session.accept(atMs: 100))
    XCTAssertEqual(session.stage, .acceptedPending)
    XCTAssertTrue(session.hasAcceptedOrPlayingOneShot)
    XCTAssertNil(session.accept(atMs: 101))
    XCTAssertNil(session.requestFrame(1))
    XCTAssertFalse(session.markImageReady(previous))
    XCTAssertFalse(session.complete(for: previous.identity))
    XCTAssertFalse(session.commit(first))
    session.consumeTime(9_000, for: first.identity)
    XCTAssertNil(session.committedFrame)
    XCTAssertEqual(session.remainingTransitionMs, 620)
    XCTAssertEqual(session.remainingDurationMs, 500)
    XCTAssertTrue(session.markImageReady(first))
    XCTAssertFalse(session.markImageReady(first))
    XCTAssertTrue(session.readiness.canCommitFirstFrame)
    XCTAssertTrue(session.commit(first))
    XCTAssertEqual(session.stage, .firstFrameCommitted)
    XCTAssertNil(session.committedBodyFrame)
    XCTAssertFalse(session.beginPlaying(for: previous.identity))
    XCTAssertTrue(session.beginPlaying(for: first.identity))
    session.consumeTime(500, for: previous.identity)
    session.consumeTime(40, for: first.identity)
    XCTAssertEqual(session.remainingTransitionMs, 580)
    session.consumeTime(Int64.max, for: first.identity)
    XCTAssertEqual(session.remainingDurationMs, 0)
    XCTAssertFalse(session.complete(for: first.identity))
    XCTAssertTrue(session.cancel(for: first.identity))
    XCTAssertEqual(session.remainingTransitionMs, 0)
    XCTAssertFalse(session.hasAcceptedOrPlayingOneShot)
  }

  // R2-04 — Every identity dimension must survive async callbacks and cross-window draws.
  func testR2_04ForeignRevisionsOwnersAndDrawRequestsAreRejected() throws {
    let current = ticket()
    var session = Session(identity: current, frameCount: 20, durationMs: 334)
    let first = try XCTUnwrap(session.accept(atMs: 0, audioClocked: true))
    let stale = [
      ticket(request: 9), ticket(performance: 9), ticket(ordinal: 9), ticket(mount: 9),
      ticket(asset: 9), ticket(dependency: 9), ticket(variant: "B"), ticket(variant: nil),
      ticket(pose: 9), ticket(owner: 9), ticket(intent: "emotion.happy"), ticket(kind: .transition),
    ]
    for other in stale {
      var foreign = Session(identity: other, frameCount: 20, durationMs: 334)
      let request = try XCTUnwrap(foreign.accept(atMs: 0))
      XCTAssertFalse(current.isSameSegment(as: other))
      XCTAssertFalse(session.markImageReady(request))
      XCTAssertFalse(session.fail(request))
      XCTAssertNil(session.resolveAudio(.ready, for: other, atMs: 100))
      XCTAssertFalse(session.cancel(for: other))
    }
    XCTAssertNil(session.resolveAudio(.ready, for: ticket(sequence: 1), atMs: 100))
    XCTAssertEqual(session.readiness, PlaybackPendingReadiness(audioState: .waiting))
    XCTAssertTrue(session.markImageReady(first))
    XCTAssertEqual(session.resolveAudio(.muted, for: current, atMs: 100), .muted)
    XCTAssertTrue(session.commit(first))

    func draw(_ request: UInt8, _ window: Int, _ generation: UInt64,
              _ frame: PlaybackIdentity) -> CrossWindowDrawToken {
      CrossWindowDrawToken(drawRequestID: id(request), windowNumber: window, generation: generation,
                           frameIdentity: frame)
    }
    let expected = draw(10, 12, 13, current)
    XCTAssertNotEqual(expected, draw(11, 12, 13, current))
    XCTAssertNotEqual(expected, draw(10, 14, 13, current))
    XCTAssertNotEqual(expected, draw(10, 12, 14, current))
    XCTAssertNotEqual(expected, draw(10, 12, 13, ticket(sequence: 1)))
  }

  // R2-05 — Both delivery orders at 180 ms and a delayed timeout must settle once.
  func testR2_05AudioDecisionSlotAndSchedulingBarrier() throws {
    for (arrival, firstResult, expected) in [
      (Int64(179), PlaybackPendingReadiness.AudioState.ready, PlaybackPendingReadiness.AudioState.ready),
      (180, .ready, .ready), (180, .timedOut, .timedOut), (181, .ready, .timedOut),
      (30, .unavailable, .unavailable), (30, .muted, .muted),
    ] {
      var session = Session(identity: ticket(), frameCount: 2, durationMs: 34)
      let frame = try XCTUnwrap(session.accept(atMs: 1_000, audioClocked: true))
      XCTAssertNil(session.resolveAudio(.timedOut, for: ticket(), atMs: 1_001))
      XCTAssertNil(session.resolveAudio(.ready, for: ticket(), atMs: 999))
      XCTAssertEqual(session.resolveAudio(firstResult, for: ticket(), atMs: 1_000 + arrival), expected)
      XCTAssertNil(session.resolveAudio(.timedOut, for: ticket(), atMs: 1_180))
      XCTAssertNil(session.resolveAudio(.ready, for: ticket(), atMs: 1_181))
      XCTAssertEqual(session.readiness.audioState, expected)
      XCTAssertFalse(session.scheduleStart(for: ticket()))
      XCTAssertFalse(session.commit(frame))
      XCTAssertTrue(session.markImageReady(frame))
      if expected == .ready {
        XCTAssertFalse(session.commit(frame))
        XCTAssertTrue(session.scheduleStart(for: ticket()))
        XCTAssertFalse(session.scheduleStart(for: ticket()))
      }
      XCTAssertTrue(session.commit(frame))
      XCTAssertNil(session.resolveAudio(.ready, for: ticket(), atMs: 1_190))
      XCTAssertEqual(session.stage, .firstFrameCommitted)
    }
  }

  func testImageFirstAndMuteBeforeScheduledAudioStarts() throws {
    var session = Session(identity: ticket(), frameCount: 2, durationMs: 34)
    let first = try XCTUnwrap(session.accept(atMs: 0, audioClocked: true))
    XCTAssertTrue(session.markImageReady(first))
    XCTAssertFalse(session.canCommit(first))
    XCTAssertEqual(session.remainingTransitionMs, 34)
    XCTAssertEqual(session.resolveAudio(.ready, for: first.identity, atMs: 170), .ready)
    XCTAssertTrue(session.scheduleStart(for: first.identity))
    XCTAssertFalse(session.revokeAudioStart(for: ticket(owner: 9), muted: true))
    XCTAssertTrue(session.revokeAudioStart(for: first.identity, muted: true))
    XCTAssertFalse(session.revokeAudioStart(for: first.identity, muted: true))
    XCTAssertFalse(session.readiness.startScheduled)
    XCTAssertEqual(session.readiness.audioState, .muted)
    XCTAssertNil(session.resolveAudio(.ready, for: first.identity, atMs: 171))
    XCTAssertTrue(session.commit(first))
  }

  func testPendingCancelOrFailureCannotBeRevivedByLateImageOrAudio() throws {
    var waiting = Session(identity: ticket(), frameCount: 2, durationMs: 34)
    let first = try XCTUnwrap(waiting.accept(atMs: 0, audioClocked: true))
    var failed = waiting
    XCTAssertTrue(failed.fail(first))
    XCTAssertTrue(waiting.cancel(for: first.identity))
    for var terminated in [failed, waiting] {
      XCTAssertFalse(terminated.markImageReady(first))
      XCTAssertNil(terminated.resolveAudio(.ready, for: first.identity, atMs: 179))
      XCTAssertNil(terminated.resolveAudio(.timedOut, for: first.identity, atMs: 180))
      XCTAssertFalse(terminated.scheduleStart(for: first.identity))
      XCTAssertFalse(terminated.commit(first))
      XCTAssertFalse(terminated.complete(for: first.identity))
      XCTAssertFalse(terminated.hasAcceptedOrPlayingOneShot)
    }
  }

  // R2-06 — Only a committed final frame can authorize a single natural completion.
  func testR2_06FinalFailureCancellationAndSuccessfulEndAreExclusive() throws {
    var session = Session(identity: ticket(), frameCount: 2, durationMs: 34)
    try start(&session)
    let final = try XCTUnwrap(session.requestFrame(1))
    XCTAssertFalse(session.complete(for: final.identity))
    var cancelled = session
    var failed = session
    XCTAssertTrue(failed.fail(final))
    XCTAssertEqual(failed.stage, .failed)
    XCTAssertEqual(failed.committedFrame?.frameIndex, 0)
    XCTAssertFalse(failed.commit(final))
    XCTAssertFalse(failed.complete(for: final.identity))
    XCTAssertFalse(failed.hasAcceptedOrPlayingOneShot)
    XCTAssertTrue(cancelled.cancel(for: ticket()))
    XCTAssertFalse(cancelled.commit(final))
    XCTAssertFalse(cancelled.complete(for: final.identity))
    XCTAssertEqual(cancelled.stage, .cancelled)
    XCTAssertTrue(session.commit(final))
    XCTAssertEqual(session.stage, .finalFrameCommitted)
    XCTAssertFalse(session.fail(final))
    XCTAssertFalse(session.complete(for: ticket()))
    XCTAssertTrue(session.complete(for: final.identity))
    XCTAssertEqual(session.stage, .completed)
    XCTAssertFalse(session.complete(for: final.identity))
    XCTAssertFalse(session.cancel(for: ticket()))
  }

  func testSingleFrameAndLoopAndInvalidInput() throws {
    var single = Session(identity: ticket(), frameCount: 1, durationMs: 17)
    try start(&single)
    XCTAssertTrue(single.complete(for: ticket()))
    var loop = Session(identity: ticket(), frameCount: 2, durationMs: 34, isOneShot: false)
    try start(&loop)
    XCTAssertFalse(loop.hasAcceptedOrPlayingOneShot)
    let tail = try XCTUnwrap(loop.requestFrame(1))
    XCTAssertTrue(loop.commit(tail))
    XCTAssertFalse(loop.complete(for: tail.identity))
    let head = try XCTUnwrap(loop.requestFrame(0))
    XCTAssertTrue(loop.commit(head))
    XCTAssertFalse(loop.commit(tail))
    var timeline = PlaybackTimelineEvaluator(identity: loop.identity)
    let late = try XCTUnwrap(timeline.requestFrame(toward: 1, in: &loop))
    let wrapped = try XCTUnwrap(timeline.requestFrame(toward: 0, in: &loop))
    XCTAssertNil(timeline.prepare(late, in: loop))
    XCTAssertNotNil(timeline.prepare(wrapped, in: loop))
    XCTAssertNotNil(timeline.commit(wrapped, in: &loop))
    XCTAssertNil(timeline.commit(late, in: &loop))
    var invalid = Session(identity: ticket(), frameCount: 0, durationMs: 0)
    XCTAssertNil(invalid.accept(atMs: 0))
    XCTAssertEqual(invalid.stage, .failed)
  }

  func testActionSourceDoesNotConferProtectionOrAudioPrivilegesAndLiftCanBeRevoked() {
    let sources: [PlaybackActionSource] = [
      .pluginApproach, .explicitMenu, .userSwallow, .autoSwallow, .desktopDrop, .reminderPerformance,
    ]
    XCTAssertEqual(Set(sources).count, 6)
    for source in sources {
      let policy = PlaybackActionPolicy(actionSource: source, priorityCap: .p3Autonomous)
      XCTAssertEqual(policy.cappedPriority(.p0PhysicalOrSafety), .p3Autonomous)
      XCTAssertNil(policy.protectionOwner)
      XCTAssertFalse(policy.audioExemption)
    }
    let reminder = PlaybackActionPolicy(actionSource: .reminderPerformance, priorityCap: .p1ExplicitUser,
                                        protectionOwner: .reminderPerformance)
    XCTAssertEqual(reminder.cappedPriority(.p2DirectTouch), .p2DirectTouch)
    XCTAssertEqual(reminder.protectionOwner, .reminderPerformance)
    XCTAssertFalse(reminder.audioExemption)
    let lift = LiftSessionToken(sessionID: id(1), mountGeneration: 2, ownerActivationID: id(3))
    let next = LiftSessionToken(sessionID: id(4), mountGeneration: 2, ownerActivationID: id(3))
    XCTAssertTrue(lift.authorizesShakeSpit(activeLift: lift, activeOwner: id(3)))
    XCTAssertFalse(lift.authorizesShakeSpit(activeLift: nil, activeOwner: id(3)))
    XCTAssertFalse(lift.authorizesShakeSpit(activeLift: next, activeOwner: id(3)))
    XCTAssertFalse(lift.authorizesShakeSpit(activeLift: lift, activeOwner: id(4)))
  }
}

extension PlaybackContractAndSolverTests {
  /// Exercises the production request -> prepare -> commit handshake with a deterministic clock.
  private struct Run {
    var session: Session
    var timeline: Timeline
    var state: Timeline.ContinuousState { timeline.currentState(in: session) }

    init(_ identity: PlaybackIdentity, start: Int, count: Int = 320,
         track: MouthTrack? = nil, cues: [Timeline.Cue] = []) throws {
      session = Session(identity: identity, frameCount: count, startFrame: start, durationMs: 5_334)
      timeline = Timeline(identity: identity, mouthTrack: track, choreography: cues)
      let first = try XCTUnwrap(session.accept(atMs: 0))
      XCTAssertEqual(state, .cleared)
      XCTAssertNil(timeline.prepare(first, in: session))
      XCTAssertTrue(session.markImageReady(first))
      _ = try XCTUnwrap(timeline.commit(first, in: &session))
      XCTAssertTrue(session.beginPlaying(for: first.identity))
    }

    @discardableResult
    mutating func step(to target: Int) throws -> [Timeline.CueID] {
      guard let request = timeline.requestFrame(toward: target, in: &session) else { return [] }
      let previous = state
      let proposed = try XCTUnwrap(timeline.prepare(request, in: session))
      XCTAssertEqual(state, previous)
      let emitted = try XCTUnwrap(timeline.commit(request, in: &session))
      XCTAssertEqual(state, proposed)
      XCTAssertNil(timeline.commit(request, in: &session))
      return emitted
    }
  }

  func testVortexIsAbsoluteAt23To28And93To98AndEveryBoundary() throws {
    var enter = try Run(ticket(), start: 23)
    XCTAssertNil(enter.state.vortexFrame)
    XCTAssertEqual(try enter.step(to: 28), [])
    XCTAssertEqual(enter.state.vortexFrame, 4)
    var exit = try Run(ticket(), start: 93)
    XCTAssertEqual(exit.state.vortexFrame, 69)
    XCTAssertEqual(try exit.step(to: 98), [])
    XCTAssertNil(exit.state.vortexFrame)
    for frame in 0..<320 {
      let expected = (24..<96).contains(frame) ? frame - 24 : nil
      XCTAssertEqual(exit.timeline.continuousState(at: frame).vortexFrame, expected, "frame \(frame)")
    }
  }

  func test34To38MustCommitVisibleContactBeforeAbsorptionAtMovingMouth() throws {
    let track = try XCTUnwrap(MouthTrack([
      .init(frame: 42, position: CorePoint(x: 0.625, y: 0.75)),
      .init(frame: 30, position: CorePoint(x: 0.375, y: 0.5)),
    ]))
    var run = try Run(ticket(), start: 34, track: track)
    XCTAssertEqual(run.state.card.opacity, 1)
    XCTAssertEqual(run.timeline.nextFrame(toward: 38, in: run.session), 36)
    XCTAssertEqual(run.timeline.nextFrame(toward: 38, in: run.session), 36)
    XCTAssertEqual(try run.step(to: 38), [.visibleContact])
    XCTAssertEqual(run.session.committedBodyFrame, 36)
    XCTAssertEqual(run.state.vortexFrame, 12)
    XCTAssertEqual(run.state.mouth, CorePoint(x: 0.5, y: 0.625))
    XCTAssertEqual(run.state.card, .visibleContact)
    XCTAssertEqual(run.state.card.opacity, 1)
    XCTAssertEqual(try run.step(to: 38), [])
    XCTAssertEqual(run.state.card, .absorbing(progress: 1.0 / 3))
    XCTAssertEqual(run.state.card.opacity, 2.0 / 3, accuracy: 1e-12)
    XCTAssertEqual(run.state.vortexFrame, 14)
    try run.step(to: 42)
    XCTAssertEqual(run.state.card.opacity, 0)
    XCTAssertEqual(run.state.mouth, CorePoint(x: 0.625, y: 0.75))
    try run.step(to: 43)
    XCTAssertEqual(run.state.card, .hidden)
  }

  func test23To97SkipsNoContactAndDoesNotReplayExpiredVortex() throws {
    var run = try Run(ticket(), start: 23)
    XCTAssertNil(run.timeline.continuousState(at: 97).vortexFrame)
    XCTAssertEqual(try run.step(to: 97), [.visibleContact])
    XCTAssertEqual(run.session.committedBodyFrame, 36)
    XCTAssertEqual(try run.step(to: 97), [])
    XCTAssertEqual(run.session.committedBodyFrame, 97)
    XCTAssertNil(run.state.vortexFrame)
    XCTAssertEqual(run.state.card, .hidden)
  }

  func test183To188BothBeatsAnd184To210CoalescesBothIDs() throws {
    var normal = try Run(ticket(), start: 183)
    XCTAssertEqual(try normal.step(to: 188), [.bellyPat(frame: 185)])
    XCTAssertEqual(try normal.step(to: 205), [])
    XCTAssertEqual(try normal.step(to: 206), [.bellyPat(frame: 206)])
    XCTAssertEqual(try normal.step(to: 319), [])

    var severe = try Run(ticket(), start: 184)
    XCTAssertEqual(try severe.step(to: 210), [.bellyPat(frame: 206)])
    XCTAssertEqual(try severe.step(to: 211), [])
    var duplicate = try Run(ticket(), start: 184)
    XCTAssertEqual(try duplicate.step(to: 185), [.bellyPat(frame: 185)])
    XCTAssertEqual(try duplicate.step(to: 185), [])
    XCTAssertEqual(try duplicate.step(to: 184), [])
    XCTAssertEqual(duplicate.session.committedBodyFrame, 185)
  }

  func test184Cancel206NeverCatchesUpAndFailedDecodeClearsEffects() throws {
    var run = try Run(ticket(), start: 184)
    let late = try XCTUnwrap(run.session.requestFrame(206))
    XCTAssertTrue(run.session.cancel(for: ticket()))
    XCTAssertNil(run.timeline.commit(late, in: &run.session))
    XCTAssertEqual(try run.step(to: 206), [])
    XCTAssertEqual(run.state, .cleared)

    var failed = try Run(ticket(), start: 30)
    XCTAssertEqual(failed.state.vortexFrame, 6)
    let contact = try XCTUnwrap(failed.session.requestFrame(36))
    XCTAssertNotNil(failed.timeline.prepare(contact, in: failed.session))
    XCTAssertTrue(failed.session.fail(contact))
    XCTAssertNil(failed.timeline.commit(contact, in: &failed.session))
    XCTAssertEqual(failed.state, .cleared)
    XCTAssertEqual(failed.session.stage, .failed)

    var replaced = try Run(ticket(), start: 28)
    var other = try Run(ticket(ordinal: 1), start: 28)
    XCTAssertEqual(replaced.timeline.currentState(in: other.session), .cleared)
    let next = try XCTUnwrap(other.session.requestFrame(29))
    XCTAssertNil(replaced.timeline.commit(next, in: &other.session))
    XCTAssertEqual(other.state.vortexFrame, 4)
  }

  func testCoalescingCutoffFallbackTransitionAndOrdinarySpit() throws {
    var active = try Run(ticket(), start: 33)
    XCTAssertEqual(active.session.swallowCoalescingAdmission, .coalesced(ticket()))
    try active.step(to: 34)
    XCTAssertEqual(active.session.swallowCoalescingAdmission, .buffered(.contactWindowClosed))
    var pending = Session(identity: ticket(), frameCount: 320, durationMs: 5_334)
    _ = pending.accept(atMs: 0)
    XCTAssertEqual(pending.swallowCoalescingAdmission, .buffered(.notPlaying))
    for identity in [ticket(intent: "emotion.happy"), ticket(kind: .transition)] {
      var fallback = try Run(identity, start: 33)
      XCTAssertEqual(fallback.state, .cleared)
      XCTAssertEqual(try fallback.step(to: 210), [])
      XCTAssertEqual(fallback.session.committedFrame?.frameIndex, 210)
    }
    var spit = try Run(ticket(intent: "plugin.buffer.spit"), start: 71)
    XCTAssertEqual(try spit.step(to: 113), [.spitVortex])
    XCTAssertEqual(try spit.step(to: 120), [.spitRelease])
    XCTAssertEqual(spit.state.card, .hidden)
    XCTAssertNil(spit.state.vortexFrame)
  }

  func testMultipleMandatoryHoldsAndOneShotStageEntriesSurviveOneLongTick() throws {
    var run = try Run(ticket(intent: "pose.arms_crossed"), start: 0, count: 61, cues: [
      .init(id: "end", frame: 60, holdMs: 75), .init(id: "peak", frame: 30, holdMs: 300),
      .init(id: "enter", frame: 5), .init(id: "anticipate", frame: 10, holdMs: 150),
      .init(id: "enter", frame: 25),
    ])
    XCTAssertEqual(try run.step(to: 100), [.choreography("enter"), .choreography("anticipate")])
    XCTAssertEqual(run.session.committedBodyFrame, 10)
    XCTAssertEqual(run.session.remainingHoldMs, 150)
    XCTAssertNil(run.session.requestFrame(11))
    run.session.consumeTime(149, for: run.session.identity)
    XCTAssertEqual(try run.step(to: 100), [])
    XCTAssertEqual(run.session.remainingHoldMs, 1)
    run.session.consumeTime(9_999, for: run.session.identity)
    XCTAssertEqual(try run.step(to: 100), [.choreography("peak")])
    XCTAssertEqual(run.session.committedBodyFrame, 30)
    XCTAssertEqual(run.session.remainingHoldMs, 300)
    run.session.consumeTime(300, for: run.session.identity)
    XCTAssertEqual(try run.step(to: 100), [.choreography("end")])
    let final = try XCTUnwrap(run.session.committedFrame?.identity)
    XCTAssertEqual(run.session.stage, .finalFrameCommitted)
    XCTAssertFalse(run.session.complete(for: final))
    run.session.consumeTime(75, for: final)
    XCTAssertTrue(run.session.complete(for: final))
  }

  func testNormalizedMouthTrackClampsEndpointsAndRejectsAmbiguousSamples() throws {
    let a = MouthTrack.Keyframe(frame: 4, position: CorePoint(x: 0.25, y: 0.5))
    let b = MouthTrack.Keyframe(frame: 8, position: CorePoint(x: 0.5, y: 1))
    let c = MouthTrack.Keyframe(frame: 16, position: CorePoint(x: 1, y: 0))
    let track = try XCTUnwrap(MouthTrack([c, a, b]))
    XCTAssertEqual(track.position(at: 0), a.position)
    XCTAssertEqual(track.position(at: 6), CorePoint(x: 0.375, y: 0.75))
    XCTAssertEqual(track.position(at: 8), b.position)
    XCTAssertEqual(track.position(at: 12), CorePoint(x: 0.75, y: 0.5))
    XCTAssertEqual(track.position(at: 99), c.position)
    XCTAssertNil(MouthTrack([]))
    XCTAssertNil(MouthTrack([a, a]))
    XCTAssertNil(MouthTrack([.init(frame: 1, position: CorePoint(x: -0.1, y: 1.01))]))
    XCTAssertNil(MouthTrack([.init(frame: 1, position: CorePoint(x: .nan, y: 0))]))
  }
}

extension PlaybackContractAndSolverTests {
  private typealias Panels = JointQuickPanelPlacementSolver
  private typealias Buckets = DecodeResolutionBucketSolver

  private func overlaps(_ a: CoreRect, _ b: CoreRect) -> Bool {
    max(a.x, b.x) < min(a.x + a.width, b.x + b.width)
      && max(a.y, b.y) < min(a.y + a.height, b.y + b.height)
  }

  private func assertInside(_ rect: CoreRect, screen: CoreRect) {
    XCTAssertGreaterThanOrEqual(rect.x, screen.x)
    XCTAssertGreaterThanOrEqual(rect.y, screen.y)
    XCTAssertLessThanOrEqual(rect.x + rect.width, screen.x + screen.width)
    XCTAssertLessThanOrEqual(rect.y + rect.height, screen.y + screen.height)
  }

  func testPanelPreferredOriginAndFlipBeforeSearchingFreeSpace() throws {
    let primary = CoreSize(width: 200, height: 260)
    let screen = CoreRect(x: 0, y: 0, width: 700, height: 520)
    let pet = CoreRect(x: 500, y: 140, width: 150, height: 200)
    let preferred = CorePoint(x: 260, y: 100)
    let result = Panels.solve(visibleFrame: screen, petFrame: pet, primarySize: primary, secondarySize: primary,
                              preferredOrigin: preferred, preferredFlyoutTarget: "pinned")
    XCTAssertEqual(result.resolution, .reversedFlyout)
    XCTAssertEqual(result.resolvedOrigin, preferred)
    XCTAssertEqual(result.secondaryFrame, CoreRect(x: 56, y: 100, width: 200, height: 260))
    XCTAssertEqual(result.presentedFlyoutTarget, "pinned")

    let beside = Panels.solve(visibleFrame: screen, petFrame: pet, primarySize: primary, secondarySize: primary,
                              preferredOrigin: CorePoint(x: 450, y: 100),
                              preferredFlyoutTarget: "pinned", preferredSide: .left)
    XCTAssertEqual(beside.resolution, .besidePet)
    XCTAssertEqual(beside.resolvedOrigin, CorePoint(x: 288, y: 110))
    XCTAssertEqual(beside.preferredOrigin, CorePoint(x: 450, y: 100))
    XCTAssertEqual(try XCTUnwrap(beside.secondaryFrame).x, 84)
  }

  func testNoPinnedFlyoutDoesNotMovePrimaryToMakeRoomForOne() {
    let result = Panels.solve(
      visibleFrame: CoreRect(x: -500, y: 0, width: 500, height: 300),
      petFrame: CoreRect(x: -130, y: 10, width: 110, height: 250),
      primarySize: CoreSize(width: 240, height: 260), secondarySize: CoreSize(width: 350, height: 260),
      preferredOrigin: CorePoint(x: -410, y: 20), preferredFlyoutTarget: String?.none
    )
    XCTAssertEqual(result.resolution, .preferred)
    XCTAssertEqual(result.resolvedOrigin, result.preferredOrigin)
    XCTAssertNil(result.secondaryFrame)
    XCTAssertNil(result.presentedFlyoutTarget)
  }

  func testNegativeScreenRemainingSpaceCollapseAndRestoration() throws {
    let primary = CoreSize(width: 220, height: 280)
    let secondary = CoreSize(width: 210, height: 280)
    let preferred = CorePoint(x: -950, y: -380)
    func place(_ screen: CoreRect, _ pet: CoreRect) -> Panels.Placement<String> {
      Panels.solve(visibleFrame: screen, petFrame: pet, primarySize: primary, secondarySize: secondary,
                   preferredOrigin: preferred, preferredFlyoutTarget: "plugin:buffer_charge")
    }
    let tall = CoreRect(x: -600, y: -400, width: 600, height: 800)
    let widePet = CoreRect(x: -500, y: -300, width: 400, height: 200)
    let free = place(tall, widePet)
    XCTAssertEqual(free.resolution, .remainingSpace)
    let a = try XCTUnwrap(free.primaryFrame), b = try XCTUnwrap(free.secondaryFrame)
    XCTAssertFalse(overlaps(a, b) || overlaps(a, widePet) || overlaps(b, widePet))
    assertInside(a, screen: tall)
    assertInside(b, screen: tall)

    let small = CoreRect(x: -450, y: -400, width: 450, height: 320)
    let pet = CoreRect(x: -150, y: -380, width: 100, height: 200)
    let collapsed = place(small, pet)
    XCTAssertEqual(collapsed.resolution, .collapsedFlyout)
    XCTAssertEqual(collapsed.preferredOrigin, preferred)
    XCTAssertNotEqual(collapsed.resolvedOrigin, preferred)
    XCTAssertEqual(collapsed.preferredFlyoutTarget, "plugin:buffer_charge")
    XCTAssertNil(collapsed.presentedFlyoutTarget)
    XCTAssertNil(collapsed.secondaryFrame)
    XCTAssertFalse(overlaps(try XCTUnwrap(collapsed.primaryFrame), pet))

    let tiny = place(CoreRect(x: -200, y: -400, width: 200, height: 200), pet)
    XCTAssertEqual(tiny.resolution, .noRoomForPrimary)
    XCTAssertNil(tiny.resolvedOrigin)
    XCTAssertNil(tiny.presentedFlyoutTarget)
    let restored = Panels.solve(
      visibleFrame: CoreRect(x: -1000, y: -400, width: 1000, height: 800), petFrame: pet,
      primarySize: primary, secondarySize: secondary, preferredOrigin: tiny.preferredOrigin,
      preferredFlyoutTarget: tiny.preferredFlyoutTarget
    )
    XCTAssertEqual(restored.resolution, .preferred)
    XCTAssertEqual(restored.resolvedOrigin, preferred)
    XCTAssertEqual(restored.presentedFlyoutTarget, "plugin:buffer_charge")
  }

  func testNegativeDisplayAndAllPetScalesWithFixedSeed() throws {
    var seed: UInt64 = 0xC0DE_1C
    func sample(_ n: UInt64) -> Double {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1
      return Double((seed >> 32) % n)
    }
    let screen = CoreRect(x: -1920, y: -720, width: 1920, height: 1080)
    for tenths in 7...22 {
      let scale = Double(tenths) / 10
      for _ in 0..<10 {
        let pet = CoreRect(x: screen.x + sample(1490), y: screen.y + sample(570),
                           width: 180 * scale, height: 222 * scale)
        let preferred = CorePoint(x: screen.x - 200 + sample(2200), y: screen.y - 100 + sample(1300))
        func solve() -> Panels.Placement<String> {
          Panels.solve(visibleFrame: screen, petFrame: pet, primarySize: CoreSize(width: 392, height: 486),
                       secondarySize: CoreSize(width: 368, height: 486), preferredOrigin: preferred,
                       preferredFlyoutTarget: "pinned")
        }
        let result = solve()
        XCTAssertEqual(result, solve())
        XCTAssertEqual(result.preferredOrigin, preferred)
        let primary = try XCTUnwrap(result.primaryFrame), secondary = try XCTUnwrap(result.secondaryFrame)
        assertInside(primary, screen: screen)
        assertInside(secondary, screen: screen)
        XCTAssertFalse(overlaps(primary, pet) || overlaps(secondary, pet) || overlaps(primary, secondary))
      }
    }
  }

  /// An exhaustive integer oracle, independent of the solver's candidate selection.
  func testPanelSolverDoesNotCollapseIfEitherHorizontalOrVerticalGapsFit() {
    let l1 = CoreSize(width: 3, height: 2), l2 = CoreSize(width: 2, height: 3)
    for width in 4...8 {
      for height in 4...7 {
        let screen = CoreRect(x: -10, y: -9, width: Double(width), height: Double(height))
        func placements(_ size: CoreSize, avoiding pet: CoreRect) -> [CoreRect] {
          var frames: [CoreRect] = []
          for x in 0...(width - Int(size.width)) {
            for y in 0...(height - Int(size.height)) {
              let rect = CoreRect(x: screen.x + Double(x), y: screen.y + Double(y),
                                  width: size.width, height: size.height)
              if !overlaps(rect, pet) { frames.append(rect) }
            }
          }
          return frames
        }
        for x in 0...(width - 2) {
          for y in 0...(height - 2) {
            let pet = CoreRect(x: screen.x + Double(x), y: screen.y + Double(y), width: 2, height: 2)
            let a = placements(l1, avoiding: pet), b = placements(l2, avoiding: pet)
            let canFitPair = a.contains { p in b.contains { !overlaps(p, $0) } }
            let result = Panels.solve(visibleFrame: screen, petFrame: pet, primarySize: l1, secondarySize: l2,
                                      preferredOrigin: nil, preferredFlyoutTarget: "test", petGap: 0, panelGap: 0)
            XCTAssertEqual(result.primaryFrame != nil, !a.isEmpty)
            XCTAssertEqual(result.secondaryFrame != nil, canFitPair, "screen \(screen), pet \(pet)")
          }
        }
      }
    }
  }

  func testRoamingSweptPathAndJumpLandingUseInflatedFootprint() throws {
    let screen = CoreRect(x: -50, y: -20, width: 350, height: 340)
    let solver = HostObstacleAvoidanceSolver(
      hostObstacleRects: [CoreRect(x: 100, y: 100, width: 50, height: 50)],
      petSize: CoreSize(width: 20, height: 30), breathingMargin: 5
    )
    XCTAssertEqual(solver.expandedObstacles, [CoreRect(x: 75, y: 65, width: 80, height: 90)])
    let start = CorePoint(x: 0, y: 110), far = CorePoint(x: 200, y: 110)
    XCTAssertTrue(solver.allowsLanding(at: far))
    XCTAssertFalse(solver.allowsRoaming(from: start, to: far))
    XCTAssertFalse(solver.allowsRoaming(from: far, to: start))
    XCTAssertEqual(solver.resolve(.jump, from: start, to: far, visibleFrame: screen), far)
    let walk = try XCTUnwrap(solver.resolve(.roam, from: start, to: far, visibleFrame: screen))
    XCTAssertTrue(solver.allowsRoaming(from: start, to: walk))
    XCTAssertLessThanOrEqual(walk.x, 75)
    let blocked = CorePoint(x: 140, y: 145)
    XCTAssertFalse(solver.allowsLanding(at: blocked))
    XCTAssertFalse(solver.allowsRoaming(from: start, to: blocked))
    let redirected = try XCTUnwrap(solver.resolve(.jump, from: start, to: blocked, visibleFrame: screen))
    XCTAssertEqual(redirected, CorePoint(x: 140, y: 155))
    XCTAssertTrue(solver.allowsLanding(at: redirected))
    XCTAssertFalse(solver.allowsLanding(at: CorePoint(x: 76, y: 66))) // Margin only.
    XCTAssertTrue(solver.allowsLanding(at: CorePoint(x: 75, y: 66)))
    XCTAssertFalse(solver.allowsRoaming(from: CorePoint(x: 0, y: 0), to: CorePoint(x: 200, y: 200)))
    XCTAssertTrue(solver.allowsRoaming(from: CorePoint(x: 0, y: 100), to: CorePoint(x: 150, y: 250)))
    XCTAssertFalse(solver.allowsRoaming(from: CorePoint(x: 130, y: 200), to: CorePoint(x: 130, y: 40)))
    XCTAssertTrue(solver.allowsRoaming(from: start, to: start))
  }

  func testNegativeScreenPerchAndNoAvailableLanding() {
    let screen = CoreRect(x: -400, y: -200, width: 400, height: 200)
    let size = CoreSize(width: 30, height: 50)
    let start = CorePoint(x: -370, y: -160)
    let wall = CoreRect(x: -250, y: -200, width: 30, height: 200)
    let end = CorePoint(x: -85, y: -160)
    let solver = HostObstacleAvoidanceSolver(hostObstacleRects: [wall], petSize: size)
    XCTAssertFalse(solver.allowsRoaming(from: start, to: end))
    XCTAssertEqual(solver.resolve(.jump, from: start, to: end, visibleFrame: screen), end)
    XCTAssertEqual(solver.resolve(.jump, from: start, to: CorePoint(x: 10, y: 10), visibleFrame: screen),
                   CorePoint(x: -30, y: -50))
    let full = HostObstacleAvoidanceSolver(hostObstacleRects: [screen], petSize: size)
    XCTAssertNil(full.resolve(.jump, from: start, to: end, visibleFrame: screen))
    XCTAssertNil(full.resolve(.roam, from: start, to: end, visibleFrame: screen))
  }

  func testDecodeBucketCeilingSourceCapAndHysteresisAround502() {
    for (pixels, expected) in [(251.0, 384), (384, 384), (384.01, 512), (502, 512), (512, 512),
                               (512.01, 768), (552, 768), (1000, 768)] {
      XCTAssertEqual(Buckets.bucket(requiredPixels: pixels, sourcePixels: 768), expected)
    }
    XCTAssertEqual(Buckets.bucket(renderedSize: CoreSize(width: 220, height: 251),
                                  backingScaleFactor: 2, sourcePixels: 768), 512)
    XCTAssertEqual(Buckets.bucket(requiredPixels: 552, sourcePixels: 576), 576)
    XCTAssertEqual(Buckets.bucket(requiredPixels: 552, sourcePixels: 384, previousBucket: 768), 384)
    XCTAssertEqual(Buckets.bucket(requiredPixels: 251, sourcePixels: 256), 256)
    XCTAssertEqual(Buckets.bucket(requiredPixels: 251, sourcePixels: 0), 0)
    XCTAssertEqual(Buckets.bucket(requiredPixels: 900, sourcePixels: 1024, previousBucket: 1024), 768)
    var bucket = 384
    for (pixels, expected) in [(502.0, 512), (513, 768), (511, 768), (513, 768), (502, 512),
                               (383, 512), (376, 384), (385, 512), (552, 768)] {
      bucket = Buckets.bucket(requiredPixels: pixels, sourcePixels: 768, previousBucket: bucket)
      XCTAssertEqual(bucket, expected, "pixels \(pixels)")
    }
  }
}
