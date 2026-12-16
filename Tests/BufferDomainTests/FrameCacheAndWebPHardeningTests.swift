import CoreGraphics
import Foundation
import ImageIO
import os
import PetCore
import XCTest
@testable import JaxBufferApp

/// Control only work order. The production cache still reserves, decodes, checks and publishes each job.
private final class ControlledFrameScheduler: FrameDecodeScheduling {
  private let jobs = OSAllocatedUnfairLock(initialState: [@Sendable () -> Void]())

  func schedule(priority: FrameDecodePriority, _ work: @escaping @Sendable () -> Void) {
    jobs.withLock { $0.append(work) }
  }

  var count: Int { jobs.withLock { $0.count } }

  func run(_ index: Int = 0) throws {
    let work = jobs.withLock { $0.indices.contains(index) ? $0.remove(at: index) : nil }
    try XCTUnwrap(work)()
  }
}

@MainActor
final class FrameCacheAndWebPHardeningTests: XCTestCase {
  private let form = "adult_naiwa"

  private func url(_ name: String) throws -> URL {
    let root = try XCTUnwrap(AppRuntimeBootstrap.locateBuiltInPackDirectory())
    return root.appendingPathComponent("images/clips/performances/\(name).webp")
  }

  private func clip(_ name: String) throws -> AnimatedWebPClip {
    try XCTUnwrap(AnimatedWebPClip(url: url(name)))
  }

  private func key(_ index: Int, revision: UInt64 = 1, size: Int = 384, patch: String? = nil) -> FrameCacheKey {
    FrameCacheKey(assetIdentity: "clip", assetRevision: revision, decodeBucketPx: size,
                  frameIndex: index, patchIdentity: patch)
  }

  private func session(ordinal: Int = 0, previous: PlaybackIdentity? = nil) -> PlaybackSessionStateMachine {
    let identity = PlaybackIdentity(
      requestID: previous?.requestID ?? UUID(), performanceID: previous?.performanceID ?? UUID(),
      segmentOrdinal: ordinal, mountGeneration: 7, assetRevision: 1, dependentAssetRevision: 1,
      poseRevision: 4, resolvedIntent: "dance.mvp", segmentKind: .body
    )
    return PlaybackSessionStateMachine(identity: identity, frameCount: 607, durationMs: 10_117)
  }

  func testR2_01LateFrameCannotRewindAndImmediateUsesSameCommitBarrier() throws {
    let scheduler = ControlledFrameScheduler()
    let cache = PetFrameCache(assetRevision: 1, scheduler: scheduler, subscribeToSystemPressure: false)
    let clip = try clip("mvp")
    var playback = session()
    let first = try XCTUnwrap(playback.accept(atMs: 0))
    let commit: @MainActor @Sendable (PlaybackFrameRequest, CGImage?) -> Void = { ticket, image in
      XCTAssertNotNil(image)
      if playback.stage == .acceptedPending {
        XCTAssertTrue(playback.markImageReady(ticket))
        XCTAssertTrue(playback.commit(ticket))
        XCTAssertTrue(playback.beginPlaying(for: ticket.identity))
      } else {
        _ = playback.commit(ticket)
      }
    }
    cache.requestFrame(first, clip: clip, decodeBucketPx: 384, completion: commit)
    XCTAssertEqual(playback.stage, .acceptedPending)
    try scheduler.run()
    XCTAssertEqual(playback.stage, .playing)
    let older = try XCTUnwrap(playback.requestFrame(38))
    let newer = try XCTUnwrap(playback.requestFrame(39))
    cache.requestFrame(older, clip: clip, decodeBucketPx: 384, completion: commit)
    cache.requestFrame(newer, clip: clip, decodeBucketPx: 384, completion: commit)
    try scheduler.run(1)
    XCTAssertEqual(playback.committedFrame, newer)
    try scheduler.run()
    XCTAssertEqual(playback.committedFrame, newer)
    XCTAssertEqual(cache.inFlightCount, 0)

    let immediate = PetFrameCache(assetRevision: 1, scheduler: ImmediateFrameDecodeScheduler(), subscribeToSystemPressure: false)
    playback = session()
    let pending = try XCTUnwrap(playback.accept(atMs: 10, audioClocked: true))
    immediate.requestFrame(pending, clip: clip, decodeBucketPx: 384) { ticket, image in
      XCTAssertNotNil(image)
      XCTAssertTrue(playback.markImageReady(ticket))
      XCTAssertFalse(playback.commit(ticket))
      XCTAssertEqual(immediate.inFlightCount, 0)  // Re-entering the cache here must not deadlock.
    }
    XCTAssertEqual(playback.stage, .acceptedPending)
    XCTAssertTrue(playback.readiness.imageReady)
    XCTAssertEqual(playback.resolveAudio(.muted, for: pending.identity, atMs: 11), .muted)
    XCTAssertTrue(playback.commit(pending))
    XCTAssertEqual(playback.stage, .firstFrameCommitted)
  }

  func testR2_02RepeatedSegmentSharesPixelsButNotPlaybackIdentity() throws {
    let scheduler = ControlledFrameScheduler()
    let cache = PetFrameCache(assetRevision: 1, scheduler: scheduler, subscribeToSystemPressure: false)
    let clip = try clip("mvp")
    var oldSession = session()
    var newSession = session(ordinal: 1, previous: oldSession.identity)
    let old = try XCTUnwrap(oldSession.accept(atMs: 0))
    let new = try XCTUnwrap(newSession.accept(atMs: 1))
    XCTAssertEqual(old.identity.frameRequestSequence, new.identity.frameRequestSequence)
    var delivered: [PlaybackFrameRequest] = []
    for ticket in [old, new] {
      cache.requestFrame(ticket, clip: clip, decodeBucketPx: 384) { request, image in
        XCTAssertNotNil(image)
        delivered.append(request)
        XCTAssertEqual(newSession.markImageReady(request), request == new)
        XCTAssertEqual(newSession.commit(request), request == new)
      }
    }
    XCTAssertEqual(scheduler.count, 1)
    try scheduler.run()
    XCTAssertEqual(delivered, [old, new])
    XCTAssertEqual(newSession.committedFrame, new)
    cache.requestFrame(new, clip: clip, decodeBucketPx: 384) { ticket, image in
      XCTAssertNotNil(image)
      delivered.append(ticket)
    }
    XCTAssertEqual(delivered, [old, new, new])
    XCTAssertEqual(scheduler.count, 0)
  }

  func testR2_03PendingReplacementHoldsClockAndRejectsOldCompletion() throws {
    let scheduler = ControlledFrameScheduler()
    let cache = PetFrameCache(assetRevision: 1, scheduler: scheduler, subscribeToSystemPressure: false)
    let clip = try clip("mvp")
    var playback = session()
    let first = try XCTUnwrap(playback.accept(atMs: 0))
    cache.requestFrame(first, clip: clip, decodeBucketPx: 384) { ticket, _ in
      XCTAssertFalse(playback.markImageReady(ticket))
      XCTAssertFalse(playback.commit(ticket))
      XCTAssertFalse(playback.complete(for: ticket.identity))
    }
    playback = session()
    let replacement = try XCTUnwrap(playback.accept(atMs: 5))
    cache.requestFrame(replacement, clip: clip, decodeBucketPx: 512) { ticket, image in
      XCTAssertEqual(image?.width, 512)
      XCTAssertTrue(playback.markImageReady(ticket))
      XCTAssertTrue(playback.commit(ticket))
    }
    playback.consumeTime(3_000, for: replacement.identity)
    try scheduler.run()
    XCTAssertEqual(playback.stage, .acceptedPending)
    XCTAssertEqual(playback.remainingDurationMs, 10_117)
    XCTAssertNil(playback.committedFrame)
    try scheduler.run()
    XCTAssertEqual(playback.committedFrame, replacement)
  }

  func testR2_09InvalidateDuringDecodeCannotWriteOrRemoveReplacement() throws {
    let stale = try XCTUnwrap(clip("mvp").decodeCGImage(at: 0, maxDimension: 384))
    let fresh = try XCTUnwrap(clip("mvp").decodeCGImage(at: 1, maxDimension: 384))
    for scenario in 0..<3 {
      let scheduler = ControlledFrameScheduler()
      let cache = PetFrameCache(assetRevision: 1, formId: form, scheduler: scheduler, subscribeToSystemPressure: false)
      let original = key(0)
      let replacement = key(0, revision: scenario == 2 ? 2 : 1)
      let formId = form
      cache.request(original, priority: .current, decode: {
        // Invalidate after the worker's first check, before its publication check.
        switch scenario {
        case 0: cache.cancel(original)  // Same key AND generation, only jobToken differs.
        case 1: cache.clear()
        default: cache.updateContext(assetRevision: 2, formId: formId)
        }
        cache.request(replacement, priority: .current, decode: { fresh })
        return stale
      }, completion: { _ in XCTFail("A discarded job must not publish") })
      try scheduler.run()
      XCTAssertNil(cache.image(for: original))
      XCTAssertEqual(cache.inFlightCount, 1)
      try scheduler.run()
      XCTAssertTrue(cache.image(for: replacement) === fresh)
      XCTAssertEqual(cache.inFlightCount, 0)
      if scenario == 2 {
        XCTAssertFalse(cache.request(original, priority: .current, decode: { stale }))
        XCTAssertNil(cache.image(for: original))
      }
    }
  }

  func testFailureCanRetryAndReentrantClearDiscardsOtherConsumers() throws {
    let scheduler = ControlledFrameScheduler()
    let cache = PetFrameCache(assetRevision: 1, scheduler: scheduler, subscribeToSystemPressure: false)
    let id = key(0)
    let image = try XCTUnwrap(clip("mvp").decodeCGImage(at: 0))
    var attempts = 0
    cache.request(id, priority: .current, decode: { nil }, completion: { frame in
      XCTAssertNil(frame)
      attempts += 1
      cache.request(id, priority: .current, decode: { image }, completion: { result in
        XCTAssertTrue(image === result)
        attempts += 1
        cache.clear()
      })
    })
    try scheduler.run()
    XCTAssertEqual(cache.inFlightCount, 1)
    cache.request(id, priority: .current, decode: { nil }, completion: { _ in XCTFail("Cleared during delivery") })
    try scheduler.run()
    XCTAssertEqual(attempts, 2)
    XCTAssertEqual(cache.totalBytes, 0)
  }

  func testConcurrentSchedulersShareOneBoundedBackgroundPool() async {
    let group = DispatchGroup()
    let activity = OSAllocatedUnfairLock(initialState: (active: 0, peak: 0, main: false, count: 0))
    for _ in 0..<24 {
      group.enter()
      ConcurrentFrameDecodeScheduler().schedule(priority: .lookahead) {
        activity.withLock {
          $0.active += 1
          $0.peak = max($0.active, $0.peak)
          $0.main = $0.main || Thread.isMainThread
        }
        Thread.sleep(forTimeInterval: 0.003)
        activity.withLock { $0.active -= 1; $0.count += 1 }
        group.leave()
      }
    }
    await withCheckedContinuation { continuation in
      group.notify(queue: .main) { continuation.resume() }
    }
    let result = activity.withLock { $0 }
    XCTAssertFalse(result.main)
    XCTAssertEqual(result.count, 24)
    XCTAssertLessThanOrEqual(result.peak, ConcurrentFrameDecodeScheduler.workerLimit)
  }

  func testBudgetUsesRowBytesAndPreservesMoreImportantFrames() throws {
    let image = try XCTUnwrap(clip("mvp").decodeCGImage(at: 0, maxDimension: 384))
    let cost = image.bytesPerRow * image.height
    let cache = PetFrameCache(assetRevision: 1, byteBudget: 2 * cost, scheduler: ImmediateFrameDecodeScheduler(), subscribeToSystemPressure: false)
    XCTAssertEqual(PetFrameCache.defaultByteBudget, 48 * 1024 * 1024)
    XCTAssertEqual(cache.lookaheadDepth(frameBytes: cost, requested: 15), 2)
    XCTAssertTrue(cache.request(key(0), priority: .current, decode: { image }))
    XCTAssertEqual(cache.lookaheadDepth(frameBytes: cost, requested: 15), 1)
    XCTAssertEqual(cache.lookaheadDepth(frameBytes: 768 * 768 * 4, requested: 15), 0)
    XCTAssertTrue(cache.request(key(1), priority: .lookahead, decode: { image }))
    XCTAssertTrue(cache.request(key(2), priority: .handoff, decode: { image }))
    XCTAssertEqual(cache.totalBytes, cost * 2)
    XCTAssertNotNil(cache.image(for: key(0)))
    XCTAssertNil(cache.image(for: key(1)))
    XCTAssertNotNil(cache.image(for: key(2)))
    XCTAssertNil(cache.image(for: key(2, size: 512)))
    XCTAssertNil(cache.image(for: key(2, patch: "green")))
    XCTAssertNil(cache.image(for: key(2, revision: 2)))
    XCTAssertFalse(cache.request(key(4), priority: .speculative, decode: { image }))
    XCTAssertTrue(cache.request(key(2), priority: .current, decode: { image }))
    XCTAssertEqual(cache.lookaheadDepth(frameBytes: cost, requested: 15), 1)
    XCTAssertTrue(cache.request(key(3), priority: .lookahead, decode: { image }))
    XCTAssertNil(cache.image(for: key(0)))
    XCTAssertNotNil(cache.image(for: key(3)))
  }

  func testPrefetchWindowStaysFullDuring1500SkippingCommitsAtAllBuckets() throws {
    let clip = try clip("mvp")
    for bucket in [384, 512, 768] {
      let cache = PetFrameCache(assetRevision: 1, scheduler: ImmediateFrameDecodeScheduler(), subscribeToSystemPressure: false)
      let image = try XCTUnwrap(clip.decodeCGImage(at: 0, maxDimension: bucket))
      let cost = image.bytesPerRow * image.height
      let scope = UUID()
      for tick in 0..<1_500 {
        let target = tick * 60 / 50
        let keys = (target...target + 10).map { key($0, size: bucket) }
        if tick > 0 { XCTAssertNotNil(cache.image(for: keys[0])) }
        XCTAssertTrue(cache.request(keys[0], priority: .current, scope: scope, decode: { image }))
        cache.updatePlaybackWindow(scope: scope, keeping: Set(keys), through: UInt64(tick))
        XCTAssertGreaterThan(cache.lookaheadDepth(frameBytes: cost, requested: 10), 0)
        for future in keys.dropFirst() where cache.image(for: future) == nil {
          XCTAssertTrue(cache.request(future, priority: .lookahead, scope: scope, decode: { image }))
        }
        XCTAssertNotNil(cache.image(for: keys[10]))
        XCTAssertLessThanOrEqual(cache.totalBytes + cache.reservedBytes, PetFrameCache.defaultByteBudget)
      }
      cache.cancelPlayback(scope: scope)
      XCTAssertGreaterThanOrEqual(cache.lookaheadDepth(frameBytes: cost, requested: 21), 21)
    }
  }

  func testDisplayBacklogIsBoundedAndRetiringOneOwnerKeepsTheSharedDecode() throws {
    let scheduler = ControlledFrameScheduler()
    let image = try XCTUnwrap(clip("mvp").decodeCGImage(at: 0, maxDimension: 384))
    let cost = image.bytesPerRow * image.height
    let cache = PetFrameCache(assetRevision: 1, byteBudget: 6 * cost, scheduler: scheduler, subscribeToSystemPressure: false)
    let scope = UUID(), shared = UUID()
    var delivered = false
    for i in 1...100 {
      XCTAssertTrue(cache.requestForDisplay(key(i), scope: scope, sequence: UInt64(i), decode: { image }) {
        _, _ in XCTFail("retired playback was called")
      })
      XCTAssertLessThanOrEqual(cache.inFlightCount, 4)
      XCTAssertLessThanOrEqual(cache.reservedBytes, cost * 4)
    }
    XCTAssertTrue(cache.requestForDisplay(key(100), scope: shared, decode: { nil }) { result, receipt in
      delivered = result === image
      receipt.markApplied()
    })
    XCTAssertTrue(cache.request(key(102), priority: .handoff, scope: scope, decode: { image }))
    XCTAssertTrue(cache.request(key(103), priority: .nextSegment, scope: scope, decode: { image }))
    XCTAssertFalse(cache.request(key(104), priority: .nextSegment, scope: scope, decode: { image }))
    cache.cancelPlayback(scope: scope)
    XCTAssertEqual(cache.inFlightCount, 1)
    XCTAssertEqual(cache.reservedBytes, cost)
    while scheduler.count > 0 { try scheduler.run() }
    XCTAssertTrue(delivered)
    XCTAssertEqual(cache.reservedBytes, 0)
    XCTAssertNil(cache.image(for: key(102)))
    XCTAssertNil(cache.image(for: key(103)))
  }

  func testCancellationReclaimsQueuedPixelsButChargesRunningDecodeUntilItReturns() throws {
    let scheduler = ControlledFrameScheduler()
    let image = try XCTUnwrap(clip("mvp").decodeCGImage(at: 0, maxDimension: 384))
    let cost = image.bytesPerRow * image.height
    let cache = PetFrameCache(assetRevision: 1, byteBudget: cost, scheduler: scheduler, subscribeToSystemPressure: false)
    for cancelDuringDecode in [true, false] {
      let scope = UUID()
      let started = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
      let finished = DispatchSemaphore(value: 0)
      XCTAssertTrue(cache.requestForDisplay(key(0), scope: scope, decode: {
        started.signal()
        _ = resume.wait(timeout: .now() + 5)
        return image
      }) { _, _ in XCTFail("retired frame reached the stage") })
      DispatchQueue.global(qos: .userInitiated).async {
        defer { finished.signal() }
        do { try scheduler.run() } catch { XCTFail("missing frame job") }
      }
      XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
      if cancelDuringDecode {
        cache.cancelPlayback(scope: scope)
        XCTAssertEqual(cache.inFlightCount, 0)
        XCTAssertEqual(cache.reservedBytes, cost)
        XCTAssertFalse(cache.request(key(1), priority: .current, decode: { image }))
      }
      resume.signal()
      XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
      if !cancelDuringDecode {
        XCTAssertEqual(cache.waitingForMainBytes, cost)
        cache.cancelPlayback(scope: scope)
      }
      XCTAssertEqual(cache.waitingForMainBytes, 0)
      XCTAssertEqual(cache.reservedBytes, 0)
      XCTAssertEqual(cache.totalBytes, 0)
      cache.holdForDisplay(image, scope: scope)
      XCTAssertEqual(cache.pendingDisplayBytes, cost)
      XCTAssertFalse(cache.request(key(2), priority: .current, decode: { image }))
      cache.cancelPlayback(scope: scope)
      XCTAssertEqual(cache.pendingDisplayBytes, 0)
    }
    let oversized = try XCTUnwrap(clip("mvp").decodeCGImage(at: 0, maxDimension: 512))
    var rejected = false
    XCTAssertTrue(cache.requestForDisplay(key(3), decode: { oversized }) { pixels, _ in rejected = pixels == nil })
    try scheduler.run()
    XCTAssertTrue(rejected)
    XCTAssertEqual(cache.reservedBytes + cache.totalBytes, 0)
  }

  func testPruningDuringCriticalPressureCannotRestorePrefetch() throws {
    let cache = PetFrameCache(assetRevision: 1, scheduler: ImmediateFrameDecodeScheduler(), subscribeToSystemPressure: false)
    let image = try XCTUnwrap(clip("mvp").decodeCGImage(at: 0, maxDimension: 384))
    let cost = image.bytesPerRow * image.height
    cache.handleMemoryPressure(.critical)
    cache.pruneTransientFrames()
    XCTAssertEqual(cache.lookaheadDepth(frameBytes: cost, requested: 10), 0)
    XCTAssertFalse(cache.request(key(0), priority: .lookahead, decode: { image }))
    var applied = false
    XCTAssertTrue(cache.requestForDisplay(key(1), decode: { image }) { pixels, receipt in
      applied = pixels === image
      receipt.markApplied()
    })
    XCTAssertTrue(applied)
    XCTAssertEqual(cache.totalBytes, 0)
    cache.handleMemoryPressure(.normal)
    XCTAssertEqual(cache.lookaheadDepth(frameBytes: cost, requested: 10), 10)
  }

  func testFrameDetailsAreSelectiveAndDiscardMeansNoConsumerAppliedPixels() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let logger = PetPerfLogger(logURL: dir.appendingPathComponent("perf.log"), summaryIntervalSeconds: .infinity)
    for (id, wait, elapsed) in [("fast", 0.001, 0.015), ("queued", 0.008, 0.009), ("slow", 0, 0.016)] {
      logger.recordAsyncStageTimestamps(kind: "frame", id: id, requestCreated: 0, queueEnqueued: 0,
        executionStarted: wait, completed: elapsed, mainReceived: elapsed, applied: elapsed)
    }
    let cache = PetFrameCache(assetRevision: 1, scheduler: ImmediateFrameDecodeScheduler(), logger: logger, subscribeToSystemPressure: false)
    let image = try XCTUnwrap(clip("mvp").decodeCGImage(at: 0, maxDimension: 384))
    var deferred: FrameApplication?
    cache.requestForDisplay(key(0), firstFrame: true, decode: { image }) { _, receipt in deferred = receipt }
    XCTAssertEqual(logger.snapshotStats().asyncStageCount, 3)
    deferred?.markApplied()
    deferred = nil
    cache.requestForDisplay(key(1), decode: { image }) { _, _ in /* stale ticket */ }
    XCTAssertEqual(logger.snapshotStats().asyncStageCount, 5)
    logger.flushSynchronouslyForTesting()
    let details = try String(contentsOf: logger.logURL, encoding: .utf8).split(separator: "\n")
      .filter { $0.contains("ASYNC.STAGES") && $0.contains("kind=frame") }
    XCTAssertEqual(details.count, 4)
    XCTAssertFalse(details.contains { $0.contains("id=fast") })
    XCTAssertTrue(details.contains { $0.contains("id=1 ") && $0.contains("discarded=0") })
    XCTAssertTrue(details.contains { $0.contains("id=2 ") && $0.contains("discarded=1") })

    let verbose = PetPerfLogger(logURL: dir.appendingPathComponent("verbose.log"), traceFrames: true)
    verbose.recordAsyncStageTimestamps(kind: "frame", id: "fast", requestCreated: 1, queueEnqueued: 1,
      executionStarted: 1, completed: 1.001, mainReceived: 1.001, applied: 1.002)
    verbose.flushSynchronouslyForTesting()
    let trace = try String(contentsOf: verbose.logURL, encoding: .utf8)
    XCTAssertTrue(trace.contains("kind=frame id=fast "))
  }

  func testHubIsSingleOwnershipScopedBoundedAndReleasedOnPressure() throws {
    let clip = try clip("mvp")
    let scheduler = ControlledFrameScheduler()
    let cache = PetFrameCache(assetRevision: 1, formId: form, scheduler: scheduler, subscribeToSystemPressure: false)
    let id = FrameCacheKey(assetIdentity: clip.url.path, assetRevision: 1, decodeBucketPx: 384, frameIndex: 0)
    cache.prewarmHub([clip], assetRevision: 0, formId: form)
    cache.prewarmHub([clip], assetRevision: 1, formId: "other")
    XCTAssertEqual(scheduler.count, 0)
    cache.prewarmHub([clip, clip], assetRevision: 1, formId: form)
    XCTAssertEqual(cache.inFlightCount, 1)
    cache.updateContext(assetRevision: 1, formId: "other")
    try scheduler.run()
    XCTAssertNil(cache.image(for: id))
    cache.updateContext(assetRevision: 1, formId: form)
    cache.prewarmHub([clip], assetRevision: 1, formId: form)
    try scheduler.run()
    let shared = try XCTUnwrap(cache.image(for: id))
    XCTAssertEqual(cache.hubCount, 1)
    for i in 1...18 {
      let other = FrameCacheKey(assetIdentity: "exit\(i)", assetRevision: 1, decodeBucketPx: 384, frameIndex: 0)
      cache.request(other, priority: .hub, hubFormId: form, decode: { shared })
    }
    XCTAssertEqual(cache.hubCount, 15)
    XCTAssertEqual(scheduler.count, 14)
    cache.handleMemoryPressure(.warning)
    while scheduler.count > 0 { try scheduler.run() }
    XCTAssertEqual(cache.hubCount, 0)
    XCTAssertEqual(cache.totalBytes, 0)
    XCTAssertEqual(cache.lookaheadDepth(frameBytes: 1, requested: 20), PetFrameCache.warningLookaheadLimit)
    cache.prewarmHub([clip], assetRevision: 1, formId: form)
    XCTAssertEqual(scheduler.count, 0)
    cache.handleMemoryPressure(.normal)
    cache.prewarmHub([clip], assetRevision: 1, formId: form)
    cache.request(id, priority: .current, decode: { nil })
    try scheduler.run()
    XCTAssertEqual(cache.hubCount, 0)
    XCTAssertEqual(cache.totalBytes, shared.bytesPerRow * shared.height)
    cache.handleMemoryPressure(.critical)
    XCTAssertNil(cache.image(for: id))
    XCTAssertEqual(cache.totalBytes, 0)
    XCTAssertEqual(cache.lookaheadDepth(frameBytes: 1, requested: 20), 0)
  }

  func testWarningPressurePreservesLeanBoundedLookaheadWhileCriticalShutsDownAndNormalRecovers() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let logger = PetPerfLogger(logURL: dir.appendingPathComponent("perf.log"), summaryIntervalSeconds: .infinity)
    let clip = try clip("mvp")

    for bucket in [384, 512, 768] {
      let cache = PetFrameCache(
        assetRevision: 1, formId: form, scheduler: ImmediateFrameDecodeScheduler(),
        logger: logger, label: "bucket-\(bucket)", subscribeToSystemPressure: false
      )
      // Decode distinct CGImages so pinning and eviction exercise real pixel objects rather than one shared pointer.
      let images = try (0..<12).map { try XCTUnwrap(clip.decodeCGImage(at: $0, maxDimension: bucket)) }
      let image = images[0]
      let cost = image.bytesPerRow * image.height
      let scope = UUID()

      // Seed normal-mode lookahead + hub + speculative entries, then enter routine macOS `.warning` pressure.
      XCTAssertTrue(cache.request(key(0, size: bucket), priority: .current, scope: scope, decode: { images[0] }))
      for i in 1...10 {
        XCTAssertTrue(cache.request(key(i, size: bucket), priority: .lookahead, scope: scope, lookaheadSlot: i, decode: { images[i] }))
      }
      let hubKey = FrameCacheKey(assetIdentity: "hub_exit", assetRevision: 1, decodeBucketPx: bucket, frameIndex: 0)
      XCTAssertTrue(cache.request(hubKey, priority: .hub, hubFormId: form, decode: { images[11] }))
      XCTAssertEqual(cache.hubCount, 1)

      cache.handleMemoryPressure(.warning)
      XCTAssertEqual(cache.currentPressureLabel, "warning")
      XCTAssertEqual(cache.hubCount, 0)
      XCTAssertNil(cache.image(for: hubKey))
      // Imminent lookahead frames (1..4) survive transition into warning; furthest-ahead frames (5..10) are shed.
      for i in 1...PetFrameCache.warningLookaheadLimit {
        XCTAssertNotNil(cache.image(for: key(i, size: bucket)), "bucket=\(bucket) imminent frame \(i) should survive")
      }
      XCTAssertNil(cache.image(for: key(10, size: bucket)))
      XCTAssertFalse(cache.request(FrameCacheKey(assetIdentity: "spec", assetRevision: 1, decodeBucketPx: bucket, frameIndex: 0),
                                   priority: .speculative, decode: { image }))
      XCTAssertFalse(cache.request(hubKey, priority: .hub, hubFormId: form, decode: { image }))
      XCTAssertEqual(cache.lookaheadDepth(frameBytes: cost, requested: 10, scope: scope), PetFrameCache.warningLookaheadLimit)

      // Steady-state 60fps playback under sustained (and repeated) `.warning` maintains 100% lookahead hits
      // while immediately shedding played `.speculative` frames so footprint stays lean.
      for tick in 1...40 {
        let depth = cache.lookaheadDepth(frameBytes: cost, requested: 10, scope: scope)
        XCTAssertEqual(depth, PetFrameCache.warningLookaheadLimit, "bucket=\(bucket) tick=\(tick)")
        let windowKeys = (tick...(tick + depth)).map { key($0, size: bucket) }
        XCTAssertNotNil(cache.image(for: windowKeys[0]), "bucket=\(bucket) tick=\(tick) must hit lookahead")
        XCTAssertTrue(cache.request(windowKeys[0], priority: .current, scope: scope, decode: { images[tick % images.count] }))
        cache.updatePlaybackWindow(scope: scope, keeping: Set(windowKeys), through: UInt64(tick))
        for (slotIdx, future) in windowKeys.dropFirst().enumerated() where cache.image(for: future) == nil {
          XCTAssertTrue(cache.request(
            future, priority: .lookahead, scope: scope, lookaheadSlot: slotIdx + 1,
            decode: { images[(tick + slotIdx + 1) % images.count] }
          ))
        }
        if tick == 15 {
          // Repeated macOS `.warning` notifications must not wipe the active lean lookahead runway.
          cache.handleMemoryPressure(.warning)
          XCTAssertNotNil(cache.image(for: key(tick + 1, size: bucket)))
        }
        XCTAssertLessThanOrEqual(cache.totalBytes, (1 + PetFrameCache.warningLookaheadLimit) * cost)
      }

      // Direct callers ignoring `lookaheadDepth` are still bounded per scope to `warningLookaheadLimit`.
      let spamScope = UUID()
      var spamAccepted = 0
      for i in 500..<520 {
        if cache.request(key(i, size: bucket), priority: .lookahead, scope: spamScope, decode: { images[i % images.count] }) {
          spamAccepted += 1
        }
      }
      XCTAssertEqual(spamAccepted, PetFrameCache.warningLookaheadLimit)
      cache.cancelPlayback(scope: spamScope)

      // `.critical` shuts down lookahead completely and drops cached images while keeping live `.current` delivery working.
      cache.handleMemoryPressure(.critical)
      XCTAssertEqual(cache.currentPressureLabel, "critical")
      XCTAssertEqual(cache.totalBytes, 0)
      XCTAssertEqual(cache.lookaheadDepth(frameBytes: cost, requested: 10, scope: scope), 0)
      XCTAssertFalse(cache.request(key(999, size: bucket), priority: .lookahead, scope: scope, decode: { image }))
      var criticalDelivered = false
      XCTAssertTrue(cache.requestForDisplay(key(1000, size: bucket), scope: scope, decode: { image }) { pixels, receipt in
        criticalDelivered = pixels === image
        receipt.markApplied()
      })
      XCTAssertTrue(criticalDelivered)
      XCTAssertEqual(cache.totalBytes, 0)

      // Recovery to `.normal` restores full lookahead depth and hub acceptance.
      cache.handleMemoryPressure(.normal)
      XCTAssertEqual(cache.currentPressureLabel, "normal")
      XCTAssertEqual(cache.lookaheadDepth(frameBytes: cost, requested: 10, scope: scope), 10)
      XCTAssertTrue(cache.request(hubKey, priority: .hub, hubFormId: form, decode: { image }))
      XCTAssertEqual(cache.hubCount, 1)
    }

    logger.recordFrameTick(totalMs: 0.5, advanceMs: 0.1, decodeMs: 0.1, gpuSyncMs: 0.1, silhouetteMs: 0, cursorMs: 0,
                           intent: "walk.normal", clip: "walk_normal_34.webp", frameIndex: 1, frameJump: 1, cadenceHz: 60)
    logger.flushSummaryNow()
    logger.flushSynchronouslyForTesting()
    let log = try String(contentsOf: logger.logURL, encoding: .utf8)
    XCTAssertTrue(log.contains("CACHE.PRESSURE") && log.contains("normal -> warning") && log.contains("lookaheadCap=\(PetFrameCache.warningLookaheadLimit)"))
    XCTAssertTrue(log.contains("warning -> critical") && log.contains("lookaheadCap=0"))
    XCTAssertTrue(log.contains("critical -> normal") && log.contains("lookaheadCap=unbounded"))
    XCTAssertTrue(log.contains("SUMMARY") && log.contains("pressure=normal(tr=") && log.contains("cache(dispHit="))
  }

  /// Verifies memory-pressure invariants under `.warning` and `.critical`:
  /// - Dual concurrent scopes (body+overlay AND jump) never starve under `.warning`
  /// - Repeated `.warning` never churns a compliant body+overlay 4-slot window
  /// - `.normal -> .warning` and tight byte-budget trim always keep closest logical slots (including in-flight slot 1, reversed clips, and re-touched frames)
  /// - `.warning` trims excess `demands` to `effectiveBudget`, signed budget never masks over-budget deficits, and `.critical` cancels consumerless `.handoff`/`.nextSegment`
  /// - `.joined` + withdrawal cannot breach `.warning` caps, and shared `CGImage` held by two scopes is billed once
  func testWarningDualScopeFairnessEvictionOrderDemandTrimAndSharedHeldBilling() throws {
    let mvp = try clip("mvp")
    let img384 = try XCTUnwrap(mvp.decodeCGImage(at: 0, maxDimension: 384))
    let img256 = try XCTUnwrap(mvp.decodeCGImage(at: 1, maxDimension: 256))
    let cost384 = img384.bytesPerRow * img384.height

    // 1. Finding 01 & 02: Dual concurrent active scopes under `.warning` + repeated `.warning` stability.
    let dualCache = PetFrameCache(assetRevision: 1, formId: form, scheduler: ImmediateFrameDecodeScheduler(), subscribeToSystemPressure: false)
    dualCache.handleMemoryPressure(.warning)
    let bodyScope = UUID(), jumpScope = UUID()
    var jumpHits = 0
    for tick in 0..<60 {
      let bDepth = dualCache.lookaheadDepth(frameBytes: cost384, requested: 10, scope: bodyScope)
      XCTAssertEqual(bDepth, PetFrameCache.warningLookaheadLimit)
      let bodyCur = FrameCacheKey(assetIdentity: "body", assetRevision: 1, decodeBucketPx: 384, frameIndex: tick)
      let overlayCur = FrameCacheKey(assetIdentity: "fx", assetRevision: 1, decodeBucketPx: 256, frameIndex: tick)
      var bodyWindow: Set<FrameCacheKey> = [bodyCur, overlayCur]
      XCTAssertTrue(dualCache.request(bodyCur, priority: .current, scope: bodyScope, decode: { img384 }))
      XCTAssertTrue(dualCache.request(overlayCur, priority: .current, scope: bodyScope, decode: { img256 }))
      for offset in 1...bDepth {
        let bk = FrameCacheKey(assetIdentity: "body", assetRevision: 1, decodeBucketPx: 384, frameIndex: tick + offset)
        let ok = FrameCacheKey(assetIdentity: "fx", assetRevision: 1, decodeBucketPx: 256, frameIndex: tick + offset)
        bodyWindow.insert(bk); bodyWindow.insert(ok)
      }
      dualCache.updatePlaybackWindow(scope: bodyScope, keeping: bodyWindow, through: UInt64(tick))
      for offset in 1...bDepth {
        let bk = FrameCacheKey(assetIdentity: "body", assetRevision: 1, decodeBucketPx: 384, frameIndex: tick + offset)
        let ok = FrameCacheKey(assetIdentity: "fx", assetRevision: 1, decodeBucketPx: 256, frameIndex: tick + offset)
        XCTAssertTrue(dualCache.request(bk, priority: .lookahead, scope: bodyScope, lookaheadSlot: offset, decode: { img384 }))
        XCTAssertTrue(dualCache.request(ok, priority: .lookahead, scope: bodyScope, lookaheadSlot: offset, decode: { img256 }))
      }

      // Repeated `.warning` must keep all 4 body+overlay slots intact!
      if tick == 10 || tick == 20 {
        let bytesBefore = dualCache.totalBytes
        dualCache.handleMemoryPressure(.warning)
        XCTAssertEqual(dualCache.totalBytes, bytesBefore, "Repeated .warning must not churn compliant body+overlay window")
        for offset in 1...bDepth {
          XCTAssertNotNil(dualCache.image(for: FrameCacheKey(assetIdentity: "body", assetRevision: 1, decodeBucketPx: 384, frameIndex: tick + offset)))
          XCTAssertNotNil(dualCache.image(for: FrameCacheKey(assetIdentity: "fx", assetRevision: 1, decodeBucketPx: 256, frameIndex: tick + offset)))
        }
      }

      // Second concurrent scope (jumpScope) must NOT be starved!
      let jDepth = dualCache.lookaheadDepth(frameBytes: cost384, requested: 8, scope: jumpScope)
      XCTAssertEqual(jDepth, PetFrameCache.warningLookaheadLimit)
      let jumpCur = FrameCacheKey(assetIdentity: "jump", assetRevision: 1, decodeBucketPx: 384, frameIndex: tick)
      if tick > 0 && dualCache.image(for: jumpCur) != nil { jumpHits += 1 }
      XCTAssertTrue(dualCache.request(jumpCur, priority: .current, scope: jumpScope, decode: { img384 }))
      var jumpWindow: Set<FrameCacheKey> = [jumpCur]
      for offset in 1...jDepth {
        jumpWindow.insert(FrameCacheKey(assetIdentity: "jump", assetRevision: 1, decodeBucketPx: 384, frameIndex: tick + offset))
      }
      dualCache.updatePlaybackWindow(scope: jumpScope, keeping: jumpWindow, through: UInt64(tick))
      for offset in 1...jDepth {
        let jk = FrameCacheKey(assetIdentity: "jump", assetRevision: 1, decodeBucketPx: 384, frameIndex: tick + offset)
        XCTAssertTrue(dualCache.request(jk, priority: .lookahead, scope: jumpScope, lookaheadSlot: offset, decode: { img384 }))
      }
    }
    XCTAssertEqual(jumpHits, 59, "Second concurrent scope must achieve 100% lookahead hits under .warning")

    // 2. Finding 03: Unified eviction order across in-flight demands, reversed clips, re-touched frames, and tight budgets.
    // (a) Frame 1 still decoding (demand, slot 1) while frames 2..10 are cached (images, slots 2..10): must keep 1..4!
    let ctrlA = ControlledFrameScheduler()
    let orderA = PetFrameCache(assetRevision: 1, scheduler: ctrlA, subscribeToSystemPressure: false)
    let scopeA = UUID()
    XCTAssertTrue(orderA.request(key(1), priority: .lookahead, scope: scopeA, lookaheadSlot: 1, decode: { img384 }))
    for i in 2...10 {
      XCTAssertTrue(orderA.request(key(i), priority: .lookahead, scope: scopeA, lookaheadSlot: i, decode: { img384 }))
      try ctrlA.run(ctrlA.count - 1)
    }
    // Re-touch frames 1..4 (raises lastUse on 2..4) and enter `.warning`.
    _ = orderA.image(for: key(2)); _ = orderA.image(for: key(3)); _ = orderA.image(for: key(4))
    orderA.handleMemoryPressure(.warning)
    XCTAssertEqual(orderA.inFlightCount, 1, "In-flight slot 1 demand must survive .normal -> .warning")
    try ctrlA.run()
    for i in 1...4 { XCTAssertNotNil(orderA.image(for: key(i)), "Imminent slot \(i) must survive") }
    for i in 5...10 { XCTAssertNil(orderA.image(for: key(i)), "Far slot \(i) must be evicted") }

    // (b) Reversed clip (frameIndex 10 -> 1 with logical lookaheadSlot 1 -> 10) + tight budget fitting current + 2 lookahead:
    let tightCache = PetFrameCache(assetRevision: 1, byteBudget: 6 * cost384, scheduler: ImmediateFrameDecodeScheduler(), subscribeToSystemPressure: false)
    let revScope = UUID()
    XCTAssertTrue(tightCache.request(key(11), priority: .current, scope: revScope, decode: { img384 }))
    for (idx, frameIdx) in (6...10).reversed().enumerated() {
      XCTAssertTrue(tightCache.request(key(frameIdx), priority: .lookahead, scope: revScope, lookaheadSlot: idx + 1, decode: { img384 }))
    }
    // Entering `.warning` halves budget to 3 * cost384 -> must keep current(11) + closest reversed slots 10(slot 1), 9(slot 2)!
    tightCache.handleMemoryPressure(.warning)
    XCTAssertNotNil(tightCache.image(for: key(11)))
    XCTAssertNotNil(tightCache.image(for: key(10)), "Closest reversed slot 1 must survive tight trim")
    XCTAssertNotNil(tightCache.image(for: key(9)), "Closest reversed slot 2 must survive tight trim")
    XCTAssertNil(tightCache.image(for: key(8)))
    XCTAssertNil(tightCache.image(for: key(7)))
    XCTAssertNil(tightCache.image(for: key(6)))

    // 3. Finding 04: `.warning` trims excess demands to effectiveBudget, signed budget never masks deficits,
    // and `.critical` cancels consumerless `.handoff` & `.nextSegment` demands so they cannot resurrect on `.normal`.
    let ctrlB = ControlledFrameScheduler()
    let trimCache = PetFrameCache(assetRevision: 1, byteBudget: 6 * cost384, scheduler: ctrlB, subscribeToSystemPressure: false)
    let trimScope = UUID()
    for i in 1...4 {
      XCTAssertTrue(trimCache.request(key(i), priority: .lookahead, scope: trimScope, lookaheadSlot: i, decode: { img384 }))
    }
    XCTAssertTrue(trimCache.request(key(20), priority: .nextSegment, scope: trimScope, decode: { img384 }))
    XCTAssertTrue(trimCache.request(key(21), priority: .handoff, scope: trimScope, decode: { img384 }))
    XCTAssertEqual(trimCache.reservedBytes, 6 * cost384)
    trimCache.handleMemoryPressure(.warning)
    XCTAssertLessThanOrEqual(trimCache.reservedBytes, 3 * cost384, ".warning must trim queued demands down to effectiveBudget")
    XCTAssertEqual(trimCache.lookaheadDepth(frameBytes: cost384, requested: 10, scope: trimScope), 1)
    trimCache.handleMemoryPressure(.critical)
    XCTAssertEqual(trimCache.reservedBytes, 0, ".critical must cancel consumerless .handoff and .nextSegment demands")
    XCTAssertEqual(trimCache.inFlightCount, 0)
    trimCache.handleMemoryPressure(.normal)
    while ctrlB.count > 0 { try ctrlB.run() }
    XCTAssertEqual(trimCache.totalBytes, 0, "Cancelled demands from .critical must never resurrect after .normal recovery")

    // 4. Finding 05: `.joined` + owner withdrawal cannot breach warning cap; shared held CGImage billed once.
    let ctrlC = ControlledFrameScheduler()
    let joinCache = PetFrameCache(assetRevision: 1, byteBudget: 2 * cost384, scheduler: ctrlC, subscribeToSystemPressure: false)
    let s1 = UUID(), s2 = UUID()
    joinCache.holdForDisplay(img384, scope: s1)
    joinCache.holdForDisplay(img384, scope: s2)
    XCTAssertEqual(joinCache.pendingDisplayBytes, cost384, "Same CGImage held by two scopes must be billed once")
    XCTAssertTrue(joinCache.requestForDisplay(key(50), scope: s1, decode: { img384 }) { _, receipt in receipt.markApplied() })
    while ctrlC.count > 0 { try ctrlC.run() }
    joinCache.cancelPlayback(scope: s1); joinCache.cancelPlayback(scope: s2)
  }

  /// Verifies that cancelling a parabolic jump via `resetJumpPhysics()` invalidates
  /// in-flight jump decodes so a late worker callback cannot repaint `jumpOverrideImage`.
  func testResetJumpPhysicsInvalidatesInFlightJumpDecode() throws {
    let root = try XCTUnwrap(AppRuntimeBootstrap.locateBuiltInPackDirectory())
    let scheduler = ControlledFrameScheduler()
    let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196), scheduler: scheduler)
    XCTAssertTrue(view.applyParabolicJumpFrame(
      clipAsset: "clips/jump_airborne_34.webp", progress: 0.4, facingLeft: false, baseDirectories: [root]
    ))
    XCTAssertGreaterThan(scheduler.count, 0)
    view.resetJumpPhysics()
    while scheduler.count > 0 { try scheduler.run() }
    XCTAssertNil(view.sprites.jumpOverrideImage, "Late jump decode after resetJumpPhysics() must be discarded")
  }

  private func read32(_ data: Data, _ offset: Int) -> Int {
    (0..<4).reduce(0) { $0 | Int(data[offset + $1]) << (8 * $1) }
  }

  private func write32(_ value: Int, in data: inout Data, at offset: Int) {
    for n in 0..<4 { data[offset + n] = UInt8(truncatingIfNeeded: value >> (8 * n)) }
  }

  /// Two actual ANMF payloads, first full then partial. No codec mocking or asset edits.
  private func fixture() throws -> (data: Data, first: Int, second: Int) {
    let full = try Data(contentsOf: url("offer_water"), options: .mappedIfSafe)
    let patch = try Data(contentsOf: url("offer_water_green"), options: .mappedIfSafe)
    let tag = Data("ANMF".utf8)
    let first = try XCTUnwrap(full.range(of: tag)?.lowerBound)
    let second = first + 8 + read32(full, first + 4)
    var data = Data(full.prefix(second))
    var start = try XCTUnwrap(patch.range(of: tag)?.lowerBound)
    for _ in 0..<418 { start += 8 + read32(patch, start + 4) }
    let end = start + 8 + read32(patch, start + 4)
    data.append(patch[start..<end])
    write32(data.count - 8, in: &data, at: 4)
    return (data, first, second)
  }

  private func open(_ bytes: Data) throws -> AnimatedWebPClip? {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".webp")
    try bytes.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    return AnimatedWebPClip(url: url)
  }

  func testRejectsTruncatedOuterAndInnerChunksEvenAfterValidOrDependentFrames() throws {
    let (valid, first, second) = try fixture()
    let parsed = try XCTUnwrap(open(valid))
    XCTAssertTrue(parsed.isFastRandomAccess)
    XCTAssertEqual(parsed.frameCount, 2)
    XCTAssertNil(try open(valid.dropLast()))
    for length in [second + 1, second + 7, second + 24, valid.count - 1] {
      var data = Data(valid.prefix(length))
      write32(data.count - 8, in: &data, at: 4)
      XCTAssertNil(try open(data), "Partial header/payload at \(length)")
    }
    for (offset, size) in [(4, 0), (16, 9), (34, 5), (second + 4, 16), (second + 4, Int(UInt32.max)),
                           (second + 28, Int(UInt32.max)), (second + 28, 0)] {
      var data = valid
      write32(size, in: &data, at: offset)
      XCTAssertNil(try open(data), "Malformed size \(size) at \(offset)")
    }
    var wrongDimensions = valid
    wrongDimensions[second + 14] -= 1
    XCTAssertNil(try open(wrongDimensions))
    var badFlags = valid
    badFlags[second + 23] |= 0x04
    XCTAssertNil(try open(badFlags))
    var badPadding = valid
    badPadding.append(contentsOf: [65, 66, 67, 68, 1, 0, 0, 0, 42, 1])
    write32(badPadding.count - 8, in: &badPadding, at: 4)
    XCTAssertNil(try open(badPadding))
    var dependent = valid
    dependent[first + 23] = 0
    write32(Int(UInt32.max), in: &dependent, at: second + 28)
    XCTAssertNil(try open(dependent), "A legal delta prefix cannot hide a malformed suffix")
  }

  func testEarlierDisposalIsRequiredForPartialFastPathAndFallbackSerializesReads() throws {
    let (source, first, second) = try fixture()
    var data = source
    data[first + 23] = 2  // Legal full no-blend, keep canvas. The next partial frame inherits it.
    let dependent = try XCTUnwrap(open(data))
    XCTAssertFalse(dependent.isFastRandomAccess)
    let expected = try (0..<2).map { index in
      try XCTUnwrap(dependent.decodeCGImage(at: index)?.dataProvider?.data as Data?)
    }
    let mismatches = OSAllocatedUnfairLock(initialState: 0)
    DispatchQueue.concurrentPerform(iterations: 32) { n in
      let pixels = dependent.decodeCGImage(at: n % 2)?.dataProvider?.data as Data?
      if pixels != expected[n % 2] { mismatches.withLock { $0 += 1 } }
    }
    XCTAssertEqual(mismatches.withLock { $0 }, 0)
    let scaled = try XCTUnwrap(dependent.decodeCGImage(at: 1, maxDimension: 384))
    XCTAssertEqual(scaled.width, 384)
    XCTAssertEqual(scaled.height, 256)
    data[first + 23] = 3
    data[second + 23] = 1  // Legal blend, still not eligible for independent-frame access.
    XCTAssertFalse(try XCTUnwrap(open(data)).isFastRandomAccess)
  }

  func testClearedIndexRejectsStalePrewarmGeneration() throws {
    let url = try url("mvp")
    let previous = try XCTUnwrap(AnimatedWebPClip.cached(url: url))
    let generation = AnimatedWebPClip.clearGeneration
    let urls = [url, url, try self.url("offer_water")]
    let pending = AnimatedWebPClip.indexPrewarm(urls: urls)
    AnimatedWebPClip.clearSharedCache()
    XCTAssertEqual(pending(), 0)
    XCTAssertNil(AnimatedWebPClip.cached(url: url, generation: generation))
    XCTAssertEqual(AnimatedWebPClip.indexPrewarm(urls: urls)(), 2)
    let current = try XCTUnwrap(AnimatedWebPClip.cached(url: url))
    XCTAssertFalse(previous === current)
    XCTAssertTrue(AnimatedWebPClip.cached(url: url) === current)
  }

  func testBundledWebPStructuresAndBothEndpoints() throws {
    let roots = [try XCTUnwrap(AppRuntimeBootstrap.locateBuiltInPackDirectory()),
                 try XCTUnwrap(AppRuntimeBootstrap.locatePluginPacksDirectory())]
    var animations = 0
    for root in roots {
      let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
      for case let file as URL in files where file.pathExtension.lowercased() == "webp" {
        try autoreleasepool {
          let clip = try XCTUnwrap(AnimatedWebPClip(url: file), file.lastPathComponent)
          XCTAssertNotNil(clip.decodeCGImage(at: 0), file.lastPathComponent)
          if clip.frameCount > 1 {
            animations += 1
            XCTAssertTrue(clip.isFastRandomAccess, file.lastPathComponent)
            XCTAssertNotNil(clip.decodeCGImage(at: clip.frameCount - 1), file.lastPathComponent)
          }
        }
      }
    }
    XCTAssertGreaterThan(animations, 0)
  }

  func testNonzeroANMFOffsetMatchesImageIOCanvas() throws {
    let (data, _, _) = try fixture()
    let clip = try XCTUnwrap(open(data))
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let reference = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 1, nil))
    XCTAssertEqual(reference.width, 576)
    XCTAssertEqual(reference.height, 384)
    for (width, height) in [(576, 384), (512, 341), (384, 256)] {
      let actual = try XCTUnwrap(clip.decodeCGImage(at: 1, maxDimension: width))
      let pixels = try render(actual, width: width, height: height)
      let expected = try render(reference, width: width, height: height)
      XCTAssertTrue(pixels == expected, "ANMF origin or vertical flip differs at \(width)")
    }
  }

  private func render(_ source: CGImage, width: Int, height: Int, overlay: CGImage? = nil) throws -> Data {
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: info))
    let rect = CGRect(x: 0, y: 0, width: width, height: height)
    context.setBlendMode(.copy)
    context.interpolationQuality = .high
    context.draw(source, in: rect)
    if let overlay {
      context.setBlendMode(.normal)
      context.draw(overlay, in: rect)
    }
    return Data(bytes: try XCTUnwrap(context.data), count: width * height * 4)
  }

  func testMVPBucketsHysteresisNativeFormatAndFootBaseline() throws {
    let mvp = try clip("mvp")
    XCTAssertEqual(mvp.pixelWidth, 768)
    XCTAssertEqual(mvp.pixelHeight, 768)
    func bucket(_ points: CGFloat, scale: CGFloat = 1, previous: Int? = nil, limit: Int = 768) -> Int {
      FrameCacheKey.decodeBucketPx(renderedSize: CGSize(width: points / 2, height: points),
                                   backingScaleFactor: scale, sourceMaxDimension: limit, previous: previous)
    }
    XCTAssertEqual(bucket(251), 384)
    XCTAssertEqual(bucket(251, scale: 2), 512)
    XCTAssertEqual(bucket(276, scale: 2), 768)
    XCTAssertEqual(bucket(383, previous: 512), 512)
    XCTAssertEqual(bucket(375, previous: 512), 384)
    XCTAssertEqual(bucket(510, previous: 768), 768)
    XCTAssertEqual(bucket(502, previous: 768), 512)
    XCTAssertEqual(bucket(552, limit: 384), 384)
    XCTAssertNil(mvp.decodeCGImage(at: -1, maxDimension: 384))
    XCTAssertNil(mvp.decodeCGImage(at: mvp.frameCount, maxDimension: 384))
    XCTAssertNil(mvp.decodeCGImage(at: 0, maxDimension: 0))
    for index in [0, 303, 606] {
      let original = try XCTUnwrap(mvp.decodeCGImage(at: index))
      for bucket in [384, 512, 768, 1024] {
        let dimension = min(bucket, 768)
        let image = try XCTUnwrap(mvp.decodeCGImage(at: index, maxDimension: bucket))
        XCTAssertEqual(image.width, dimension)
        XCTAssertEqual(image.height, dimension)
        XCTAssertEqual(image.colorSpace?.name, CGColorSpace.sRGB)
        XCTAssertEqual(image.bitsPerComponent, 8)
        XCTAssertEqual(image.bitsPerPixel, 32)
        XCTAssertEqual(image.alphaInfo, .premultipliedFirst)
        XCTAssertTrue(image.bitmapInfo.contains(.byteOrder32Little))
        let actual = try render(image, width: dimension, height: dimension)
        let expected = try render(original, width: dimension, height: dimension)
        XCTAssertTrue(actual == expected, "MVP \(index) at \(bucket) differs from full-frame scaling")
        let foot = actual.indices.reversed().first { $0 % 4 == 3 && actual[$0] > 32 }
        let baseline = expected.indices.reversed().first { $0 % 4 == 3 && expected[$0] > 32 }
        XCTAssertNotNil(foot)
        XCTAssertEqual(foot, baseline)
      }
    }
  }

  func testWaterPatchPixelsMatchSingleResampleIncludingOffsetsAndTransparentEndpoints() throws {
    let water = try clip("offer_water")
    let variants: [AnimatedWebPClip?] = [nil, try clip("offer_water_green"), try clip("offer_water_tongue"),
                                        try clip("offer_water_brown")]
    var cups = [Int: Set<Data>]()
    for index in [0, 418, 839] {
      let base = try XCTUnwrap(water.decodeCGImage(at: index))
      for variant in variants {
        let native = try XCTUnwrap(water.decodeCGImage(at: index, replacingRegionWith: variant))
        let reference = try render(base, width: 576, height: 384, overlay: variant?.decodeCGImage(at: index))
        XCTAssertEqual(try render(native, width: 576, height: 384), reference)
        for (bucket, width, height) in [(384, 384, 256), (512, 512, 341), (768, 576, 384)] {
          let frame = try XCTUnwrap(water.decodeCGImage(at: index, maxDimension: bucket, replacingRegionWith: variant))
          XCTAssertEqual(frame.width, width)
          XCTAssertEqual(frame.height, height)
          let actual = try render(frame, width: width, height: height)
          let expected = try render(native, width: width, height: height)
          XCTAssertTrue(actual == expected, "\(variant?.url.lastPathComponent ?? "base") f=\(index) at \(bucket)")
          let original = try render(base, width: width, height: height)
          if index == 418 {
            let scale = CGFloat(width) / 576
            let cup = CGRect(x: 240 * scale, y: 155 * scale, width: 96 * scale, height: 100 * scale).integral
            let crop = try XCTUnwrap(frame.cropping(to: cup))
            cups[bucket, default: []].insert(try render(crop, width: crop.width, height: crop.height))
            // Above the patch, the face must remain byte-for-byte identical.
            let headEnd = Int(110 * scale) * width * 4
            XCTAssertTrue(actual.prefix(headEnd) == original.prefix(headEnd))
          } else {
            XCTAssertTrue(actual == original, "Transparent patch changed the idle handoff")
          }
        }
      }
    }
    for bucket in [384, 512, 768] { XCTAssertEqual(cups[bucket]?.count, 4) }
  }

  private func waitForValidation(
    _ state: () -> CatalogAvailabilityState
  ) async throws -> CatalogAvailabilityState {
    let deadline = ContinuousClock.now + .seconds(5)
    while state() == .validating, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    return state()
  }

  func testCatalogThreeStatesSynchronousCompatibilityAndStaleRevision() async throws {
    let registry = PackRegistry()
    let availability = BasicDanceCatalog.Availability()
    let root = try XCTUnwrap(AppRuntimeBootstrap.locateBuiltInPackDirectory())
    let dance = "dance.victory"
    let pose = NaiwaExpansionPoseCatalog.armsCrossed
    func install(_ path: String, declaredFrames: Int? = nil) {
      let recipes = [dance: PerformanceRecipe(intentId: dance, clipAsset: path, clipFrameCount: declaredFrames, frameRate: 60),
                     pose: PerformanceRecipe(intentId: pose, clipAsset: path, frameRate: 60)]
      let manifest = FormManifest(formId: form, displayName: form, defaultIntentId: dance, intents: recipes)
      registry.registerInMemoryPack(.init(packId: "test.catalog", displayName: "Catalog", forms: [form: manifest]),
                                    layer: .userOverride, rootDirectory: root)
    }
    func dances() -> CatalogAvailabilityState { availability.state(in: registry, formId: form) }
    func poses() -> CatalogAvailabilityState { NaiwaExpansionPoseCatalog.availabilityState(in: registry, formId: form) }
    XCTAssertEqual(dances(), .empty)
    XCTAssertEqual(poses(), .empty)
    let before = PetPerfLogger.shared.snapshotMainThreadCalls().mainColdDecodeCalls
    install("clips/rain_walk.webp")
    XCTAssertEqual(dances(), .validating)
    XCTAssertEqual(poses(), .validating)
    XCTAssertEqual(availability.performances(in: registry, formId: form), [dance])
    XCTAssertTrue(NaiwaExpansionPoseCatalog.isPlayable(pose, in: registry, formId: form))
    XCTAssertEqual(PetPerfLogger.shared.snapshotMainThreadCalls().mainColdDecodeCalls, before)
    XCTAssertEqual(dances(), .validating)
    let readyDances = try await waitForValidation(dances)
    let readyPoses = try await waitForValidation(poses)
    XCTAssertEqual(readyDances, .ready([dance]))
    XCTAssertEqual(readyPoses, .ready([pose]))

    BasicDanceCatalog.invalidateCache()
    XCTAssertEqual(dances(), .validating)
    XCTAssertEqual(poses(), .validating)
    install("clips/does-not-exist.webp")
    XCTAssertEqual(dances(), .empty)
    XCTAssertEqual(poses(), .empty)
    XCTAssertTrue(availability.performances(in: registry, formId: form).isEmpty)
    install("clips/rain_walk.webp")
    XCTAssertEqual(dances(), .validating)
    let final = try await waitForValidation(dances)
    XCTAssertEqual(final, .ready([dance]))
    install("clips/rain_walk.webp", declaredFrames: 999_999)
    XCTAssertEqual(dances(), .validating)
    let invalid = try await waitForValidation(dances)
    XCTAssertEqual(invalid, .empty)
    XCTAssertEqual(availability.state(in: registry, formId: "other"), .empty)
    BasicDanceCatalog.invalidateCache()
  }

  func testCatalogValidatingPreflightNeverOpensUncachedWebPOnMainThread() async throws {
    let registry = PackRegistry()
    let availability = BasicDanceCatalog.Availability()
    let root = try XCTUnwrap(AppRuntimeBootstrap.locateBuiltInPackDirectory())
    let clipRel = "clips/performances/synchronized_crew.webp"
    let clipURL = root.appendingPathComponent("images/\(clipRel)")
    let dance = "dance.synchronized_crew"
    let recipes = [dance: PerformanceRecipe(intentId: dance, clipAsset: clipRel, frameRate: 60)]
    let manifest = FormManifest(formId: form, displayName: form, defaultIntentId: dance, intents: recipes)
    registry.registerInMemoryPack(.init(packId: "test.nomainopen", displayName: "NoMainOpen", forms: [form: manifest]),
                                  layer: .userOverride, rootDirectory: root)
    BasicDanceCatalog.invalidateCache()
    AnimatedWebPClip.clearSharedCache()
    let generation = AnimatedWebPClip.clearGeneration
    XCTAssertNil(AnimatedWebPClip.cachedIfPresent(url: clipURL, generation: generation))
    let logger = PetPerfLogger.shared
    let sink = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".log")
    logger.resetForTesting(logURL: sink)
    defer { try? FileManager.default.removeItem(at: sink); BasicDanceCatalog.invalidateCache() }

    XCTAssertEqual(availability.state(in: registry, formId: form), .validating)
    XCTAssertTrue(availability.performances(in: registry, formId: form).contains(dance))
    let ready = try await waitForValidation { availability.state(in: registry, formId: form) }
    XCTAssertEqual(ready, .ready([dance]))
    logger.flushSynchronouslyForTesting()
    let log = try String(contentsOf: sink, encoding: .utf8)
    XCTAssertFalse(log.contains("CLIP.OPEN") && log.contains("onMain=1") && log.contains("synchronized_crew.webp"),
                   "Validating catalog preflight must not open uncached WebP clips on the main thread")
  }

  func testPrewarmActiveFormClipsEliminatesColdMainThreadOpenEnforcesOwnershipAndUnmapsDormantData() async throws {
    AnimatedWebPClip.setPressureLevelOverrideForTesting(0)
    defer { AnimatedWebPClip.setPressureLevelOverrideForTesting(nil) }
    let builtinRoot = try XCTUnwrap(AppRuntimeBootstrap.locateBuiltInPackDirectory())
    let pluginsRoot = try XCTUnwrap(AppRuntimeBootstrap.locatePluginPacksDirectory())
    let bufferPlugin = pluginsRoot.appendingPathComponent("buffer_charge", isDirectory: true)
    let registry = PackRegistry()
    registry.registerPackDirectory(builtinRoot, layer: .builtIn)
    XCTAssertTrue(registry.registerPluginPack(moduleId: "buffer_charge", directory: bufferPlugin))
    NativeAudioPlayer.shared.preloadPluginAudio(
      owner: "buffer_charge", audioMap: registry.pluginAudioFiles(moduleId: "buffer_charge"), baseDirectory: bufferPlugin
    )
    defer { NativeAudioPlayer.shared.unloadPluginAudio(owner: "buffer_charge") }
    let liveActivation = try XCTUnwrap(NativeAudioPlayer.shared.ownerActivationID(for: "buffer_charge"))

    AnimatedWebPClip.clearSharedCache()
    let generation = AnimatedWebPClip.clearGeneration
    let revision = registry.formAssetsRevision
    let dirs = registry.prioritizedAssetDirectories
    let clipNames = [
      "clips/t_idle_to_strut_60.webp",
      "clips/t_idle_to_sit_chin.webp",
      "clips/sit_ledge_chin.webp",
      "clips/pose_kungfu.webp",
      "clips/t_idle_to_walk_34.webp",
      "clips/walk_normal_34.webp",
      "clips/performances/mvp.webp",
      "plugin://buffer_charge/clips/buffer_vortex_swallow.webp",
    ]
    let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196))
    view.playback.registryDidChange(registry)
    view.visualURLResolver = { [weak registry] in registry?.resolveSafeVisualURL(named: $0) }
    view.pluginAssetOwner = { [weak registry] in registry?.pluginAudioOwner(for: $0) }

    let sink = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".log")
    PetPerfLogger.shared.resetForTesting(logURL: sink)
    defer { try? FileManager.default.removeItem(at: sink) }

    var batches: [(Int, [AnimatedWebPClip.PrewarmedClipEntry])] = []
    let expectedNames = Set(clipNames)
    let done = expectation(description: "all active form clips prewarmed")
    AnimatedWebPClip.prewarmActiveFormIndexAsync(
      clipNames: clipNames,
      assetDirectories: dirs,
      pluginRoots: registry.pluginPackRootEntries,
      pluginActivations: ["buffer_charge": liveActivation],
      generation: generation
    ) { batchIndex, entries in
      batches.append((batchIndex, entries))
      let snapshot = PetPlaybackSessionController.PrewarmedClipSnapshot(
        registryRevision: revision, clearGeneration: generation, formId: self.form,
        batchIndex: batchIndex, baseDirectories: dirs, entries: entries
      )
      view.installPrewarmedClips(snapshot)
      let resolved = Set(batches.flatMap { $0.1.map(\.name) })
      if resolved == expectedNames { done.fulfill() }
    }
    await fulfillment(of: [done], timeout: 10.0)
    XCTAssertGreaterThanOrEqual(batches.count, 2)

    // Finding 12: Pre-indexed shared clips must NOT keep file-backed mmaps resident after header indexing!
    for entry in batches.flatMap(\.1) {
      XCTAssertFalse(entry.clip.hasResidentLazyMappingForTesting, "\(entry.name) should unmap immediately after header parse")
    }

    // Every prewarmed clip must already reside in `view.playback`'s verified cache and resolve with zero main-thread CLIP.OPEN.
    for name in clipNames {
      XCTAssertTrue(view.playback.hasCachedAnimatedClipForTesting(named: name, baseDirectories: dirs), name)
      let clip = try XCTUnwrap(view.playback.resolveAnimatedClip(named: name, baseDirectories: dirs), name)
      XCTAssertGreaterThan(clip.frameCount, 1)
    }
    // Finding 12: Decoding lazily maps on demand and `releaseDormantMappings()` unmaps it cleanly!
    let mvpClip = try XCTUnwrap(view.playback.resolveAnimatedClip(named: "clips/performances/mvp.webp", baseDirectories: dirs))
    XCTAssertNotNil(mvpClip.decodeCGImage(at: 0, maxDimension: 384))
    XCTAssertTrue(mvpClip.hasResidentLazyMappingForTesting)
    AnimatedWebPClip.releaseDormantMappings()
    XCTAssertFalse(mvpClip.hasResidentLazyMappingForTesting)
    // Subsequent decode seamlessly re-maps!
    XCTAssertNotNil(mvpClip.decodeCGImage(at: 1, maxDimension: 384))

    // Finding 09: Different `baseDirectories` (plugin-only) must NOT return the built-in cached clip!
    XCTAssertNil(view.playback.resolveAnimatedClip(named: "clips/walk_normal_34.webp", baseDirectories: [bufferPlugin]))

    PetPerfLogger.shared.flushSynchronouslyForTesting()
    let lines = try String(contentsOf: sink, encoding: .utf8).split(separator: "\n").map(String.init)
    XCTAssertFalse(
      lines.contains { ($0.contains("CLIP.OPEN") || $0.contains("HITCH.CLIP_OPEN")) && $0.contains("onMain=1") },
      "Prewarmed active-form clips must not emit main-thread CLIP.OPEN or HITCH.CLIP_OPEN"
    )

    // Finding 10 & 14 & R2-13: Assert using UNFILTERED `rawAnimatedClipCacheCountForTesting` / `rawHasAnimatedClipEntryForTesting`
    // that stale registryRevision, mismatched formId, mismatched activationID, and stale clearGeneration are NEVER WRITTEN.
    let freshView = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196))
    freshView.playback.registryDidChange(registry)
    freshView.playback.updateFormContext(registry.forms[form], attachmentCatalog: [:])
    let firstEntries = try XCTUnwrap(batches.first?.1)
    _ = try XCTUnwrap(firstEntries.first?.name)
    freshView.installPrewarmedClips(.init(
      registryRevision: revision &+ 1, clearGeneration: generation, formId: form,
      batchIndex: 0, baseDirectories: dirs, entries: firstEntries
    ))
    XCTAssertEqual(freshView.playback.rawAnimatedClipCacheCountForTesting, 0,
                   "Stale registryRevision snapshot must never be written into animatedClipCache")

    freshView.installPrewarmedClips(.init(
      registryRevision: revision, clearGeneration: generation, formId: "other_form",
      batchIndex: 0, baseDirectories: dirs, entries: firstEntries
    ))
    XCTAssertEqual(freshView.playback.rawAnimatedClipCacheCountForTesting, 0,
                   "Mismatched formId snapshot must never be written into animatedClipCache")

    // Plugin entry with mismatched activationID must be rejected BEFORE inserting into cache.
    if let pluginEntry = batches.flatMap(\.1).first(where: { $0.pluginModuleId == "buffer_charge" }) {
      let mismatched = AnimatedWebPClip.PrewarmedClipEntry(
        name: pluginEntry.name, url: pluginEntry.url, clip: pluginEntry.clip,
        pluginModuleId: "buffer_charge", pluginActivationID: UUID()
      )
      freshView.installPrewarmedClips(.init(
        registryRevision: revision, clearGeneration: generation, formId: form,
        batchIndex: 0, baseDirectories: dirs, entries: [mismatched]
      ))
      XCTAssertFalse(freshView.playback.rawHasAnimatedClipEntryForTesting(named: pluginEntry.name),
                     "Mismatched plugin activationID must never be written into animatedClipCache")
    }

    AnimatedWebPClip.clearSharedCache()
    freshView.installPrewarmedClips(.init(
      registryRevision: revision, clearGeneration: generation, formId: form,
      batchIndex: 0, baseDirectories: dirs, entries: firstEntries
    ))
    XCTAssertEqual(freshView.playback.rawAnimatedClipCacheCountForTesting, 0,
                   "Stale clearGeneration snapshot must never be written into animatedClipCache")
  }

  /// Verifies cross-scope lookahead fairness, handoff preemption, joined demotion, and sequence-fenced pressure updates:
  /// - Gate 1: Scope A played 30 frames before Scope B starts; tight `.warning` budget must NEVER starve A (60/60 hits each!)
  /// - Gate 2: Cached imminent slot 1 + queued far slots 2,3,4 + incoming `.handoff` cancels far demand 4 and retains `[1,2,3,handoff]`
  /// - Gate 3: `.joined` + B advancing off shared `.current` NEVER breaches A's `.warning` slot cap; `holdForDisplay` & `.current` reclaim far queued demands
  /// - Gate 5: Sequence-numbered `SystemMemoryPressureMonitor` ignores late initial `.critical(seq=1)` after live `.normal(seq=2)`
  func testCrossScopeRelativeFairnessUnifiedPreemptionJoinedDemotionAndPressureSequenceFence() throws {
    let mvp = try clip("mvp")
    let img384 = try XCTUnwrap(mvp.decodeCGImage(at: 0, maxDimension: 384))
    let cost = img384.bytesPerRow * img384.height
    func k(_ id: String, _ idx: Int) -> FrameCacheKey {
      FrameCacheKey(assetIdentity: id, assetRevision: 1, decodeBucketPx: 384, frameIndex: idx)
    }

    // --- Gate 1: Cross-scope fairness under tight budget (A played 30 frames, B starts at 0, budget 12 -> warning 6) ---
    let fairCache = PetFrameCache(
      assetRevision: 1, byteBudget: 12 * cost,
      scheduler: ImmediateFrameDecodeScheduler(), subscribeToSystemPressure: false
    )
    let scopeA = UUID(), scopeB = UUID()
    // Advance A through 30 frames first.
    for tick in 0..<30 {
      let cur = k("A", tick)
      var win: Set<FrameCacheKey> = [cur]
      for off in 1...4 { win.insert(k("A", tick + off)) }
      XCTAssertTrue(fairCache.requestForDisplay(cur, scope: scopeA, sequence: UInt64(tick + 1), decode: { img384 }) { _, r in r.markApplied() })
      fairCache.updatePlaybackWindow(scope: scopeA, keeping: win, through: UInt64(tick + 1))
      for off in 1...4 {
        XCTAssertTrue(fairCache.request(k("A", tick + off), priority: .lookahead, scope: scopeA, lookaheadSlot: off, decode: { img384 }))
      }
    }
    // Start B at frame 0 with 4 lookahead frames.
    XCTAssertTrue(fairCache.requestForDisplay(k("B", 0), scope: scopeB, sequence: 1, decode: { img384 }) { _, r in r.markApplied() })
    fairCache.updatePlaybackWindow(scope: scopeB, keeping: Set((0...4).map { k("B", $0) }), through: 1)
    for off in 1...4 {
      XCTAssertTrue(fairCache.request(k("B", off), priority: .lookahead, scope: scopeB, lookaheadSlot: off, decode: { img384 }))
    }
    // Enter `.warning` (effectiveBudget = 6 frames: 2 current + 4 lookahead shared fairly between A and B).
    fairCache.handleMemoryPressure(.warning)
    XCTAssertGreaterThanOrEqual(fairCache.lookaheadDepth(frameBytes: cost, requested: 4, scope: scopeA), 2, "Older scope A must not be starved")
    XCTAssertGreaterThanOrEqual(fairCache.lookaheadDepth(frameBytes: cost, requested: 4, scope: scopeB), 2, "Newer scope B must not be starved")

    var hitsA = 0, hitsB = 0
    for step in 0..<60 {
      let aIdx = 30 + step
      let bIdx = 1 + step
      if fairCache.image(for: k("A", aIdx)) != nil { hitsA += 1 }
      let aDepth = fairCache.lookaheadDepth(frameBytes: cost, requested: 4, scope: scopeA)
      XCTAssertGreaterThanOrEqual(aDepth, 1, "Scope A depth collapsed at step \(step)")
      XCTAssertTrue(fairCache.requestForDisplay(k("A", aIdx), scope: scopeA, sequence: UInt64(31 + step), decode: { img384 }) { _, r in r.markApplied() })
      let aWin = Set((0...aDepth).map { k("A", aIdx + $0) })
      fairCache.updatePlaybackWindow(scope: scopeA, keeping: aWin, through: UInt64(31 + step))
      for off in 1...aDepth {
        XCTAssertTrue(fairCache.request(k("A", aIdx + off), priority: .lookahead, scope: scopeA, lookaheadSlot: off, decode: { img384 }))
      }

      if fairCache.image(for: k("B", bIdx)) != nil { hitsB += 1 }
      let bDepth = fairCache.lookaheadDepth(frameBytes: cost, requested: 4, scope: scopeB)
      XCTAssertGreaterThanOrEqual(bDepth, 1, "Scope B depth collapsed at step \(step)")
      XCTAssertTrue(fairCache.requestForDisplay(k("B", bIdx), scope: scopeB, sequence: UInt64(2 + step), decode: { img384 }) { _, r in r.markApplied() })
      let bWin = Set((0...bDepth).map { k("B", bIdx + $0) })
      fairCache.updatePlaybackWindow(scope: scopeB, keeping: bWin, through: UInt64(2 + step))
      for off in 1...bDepth {
        XCTAssertTrue(fairCache.request(k("B", bIdx + off), priority: .lookahead, scope: scopeB, lookaheadSlot: off, decode: { img384 }))
      }
    }
    XCTAssertEqual(hitsA, 60, "Older scope A must achieve 60/60 lookahead hits under tight .warning budget")
    XCTAssertEqual(hitsB, 60, "Newer scope B must achieve 60/60 lookahead hits under tight .warning budget")

    // Also prove a freshly cleared scope A (0 lookahead) recovers immediately by reclaiming B's far slots 3 & 4!
    fairCache.cancelPlayback(scope: scopeA)
    XCTAssertTrue(fairCache.requestForDisplay(k("A", 200), scope: scopeA, sequence: 1, decode: { img384 }) { _, r in r.markApplied() })
    XCTAssertEqual(fairCache.lookaheadDepth(frameBytes: cost, requested: 4, scope: scopeA), 2)
    XCTAssertTrue(fairCache.request(k("A", 201), priority: .lookahead, scope: scopeA, lookaheadSlot: 1, decode: { img384 }))
    XCTAssertNotNil(fairCache.image(for: k("A", 201)))

    // --- Gate 2 (R2-02): Cached imminent slot 1 + queued slots 2,3,4 + incoming `.handoff` -> retains [1,2,3,handoff] ---
    let ctrl2 = ControlledFrameScheduler()
    let handoffCache = PetFrameCache(assetRevision: 1, byteBudget: 8 * cost, scheduler: ctrl2, subscribeToSystemPressure: false)
    handoffCache.handleMemoryPressure(.warning) // effectiveBudget = 4 * cost
    let s2 = UUID()
    XCTAssertTrue(handoffCache.request(k("H", 1), priority: .lookahead, scope: s2, lookaheadSlot: 1, decode: { img384 }))
    try ctrl2.run() // slot 1 is now cached!
    for i in 2...4 {
      XCTAssertTrue(handoffCache.request(k("H", i), priority: .lookahead, scope: s2, lookaheadSlot: i, decode: { img384 }))
    }
    XCTAssertTrue(handoffCache.request(k("H", 9), priority: .handoff, scope: s2, decode: { img384 }))
    XCTAssertNotNil(handoffCache.image(for: k("H", 1)), "Imminent cached slot 1 must survive handoff admission")
    while ctrl2.count > 0 { try ctrl2.run() }
    XCTAssertNotNil(handoffCache.image(for: k("H", 1)))
    XCTAssertNotNil(handoffCache.image(for: k("H", 2)))
    XCTAssertNotNil(handoffCache.image(for: k("H", 3)))
    XCTAssertNil(handoffCache.image(for: k("H", 4)), "Furthest queued slot 4 must be cancelled for handoff")
    XCTAssertNotNil(handoffCache.image(for: k("H", 9)))

    // --- Gate 3 (R2-03 & R2-04): `.joined` + current demotion cannot breach warning cap; holdForDisplay & current reclaim far demands ---
    let ctrl3 = ControlledFrameScheduler()
    let joinCache = PetFrameCache(assetRevision: 1, byteBudget: 16 * cost, scheduler: ctrl3, subscribeToSystemPressure: false)
    joinCache.handleMemoryPressure(.warning)
    let ownerA = UUID(), ownerB = UUID()
    let sharedK = k("SHARED", 0)
    XCTAssertTrue(joinCache.requestForDisplay(sharedK, scope: ownerB, sequence: 1, decode: { img384 }) { _, r in r.markApplied() })
    // A joins B's in-flight display decode as lookahead slot 5, then tries to add 4 more slots (1..4).
    XCTAssertTrue(joinCache.request(sharedK, priority: .lookahead, scope: ownerA, lookaheadSlot: 5, decode: { img384 }))
    for slot in 1...4 {
      _ = joinCache.request(k("ONLYA", slot), priority: .lookahead, scope: ownerA, lookaheadSlot: slot, decode: { img384 })
      XCTAssertLessThanOrEqual(joinCache.lookaheadSlotStatsForTesting(scope: ownerA).slots, PetFrameCache.warningLookaheadLimit)
    }
    // B advances to a new cold display frame (demoting sharedK's B claim) -> A STILL has <= 4 lookahead slots!
    XCTAssertTrue(joinCache.requestForDisplay(k("BNEW", 1), scope: ownerB, sequence: 2, decode: { img384 }) { _, r in r.markApplied() })
    XCTAssertLessThanOrEqual(joinCache.lookaheadSlotStatsForTesting(scope: ownerA).slots, PetFrameCache.warningLookaheadLimit)
    while ctrl3.count > 0 { try ctrl3.run() }
    XCTAssertLessThanOrEqual(joinCache.lookaheadSlotStatsForTesting(scope: ownerA).slots, PetFrameCache.warningLookaheadLimit)

    // R2-04: holdForDisplay and requestForDisplay(.current) immediately trim queued lookahead down to effectiveBudget (4).
    let ctrl4 = ControlledFrameScheduler()
    let tight4 = PetFrameCache(assetRevision: 1, byteBudget: 8 * cost, scheduler: ctrl4, subscribeToSystemPressure: false)
    tight4.handleMemoryPressure(.warning) // effectiveBudget = 4 * cost
    let s4 = UUID()
    for i in 1...4 {
      XCTAssertTrue(tight4.request(k("Q", i), priority: .lookahead, scope: s4, lookaheadSlot: i, decode: { img384 }))
    }
    XCTAssertEqual(tight4.reservedBytes, 4 * cost)
    tight4.holdForDisplay(img384, scope: s4)
    XCTAssertLessThanOrEqual(tight4.reservedBytes + tight4.pendingDisplayBytes, 4 * cost, "holdForDisplay must trim far queued demands")
    tight4.holdForDisplay(nil, scope: s4)
    XCTAssertTrue(tight4.request(k("Q", 4), priority: .lookahead, scope: s4, lookaheadSlot: 4, decode: { img384 }))
    XCTAssertEqual(tight4.reservedBytes, 4 * cost)
    XCTAssertTrue(tight4.requestForDisplay(k("CUR", 1), scope: s4, sequence: 1, decode: { img384 }) { _, r in r.markApplied() })
    XCTAssertLessThanOrEqual(tight4.reservedBytes, 4 * cost, "current display request must preempt far queued demand")

    // --- Gate 5 (R2-05): Sequence-numbered pressure monitor prevents stale initial snapshot from overwriting recovery ---
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = PetPerfLogger(logURL: dir.appendingPathComponent("perf.log"), summaryIntervalSeconds: .infinity)
    let monitor = SystemMemoryPressureMonitor.makeForTesting()
    monitor.broadcast(.critical)
    let staleInitial = monitor.currentSnapshot() // seq=1, critical
    let seqCache = PetFrameCache(
      assetRevision: 1, scheduler: ImmediateFrameDecodeScheduler(), logger: log,
      label: "seq-test", subscribeToSystemPressure: true, pressureMonitor: monitor
    )
    XCTAssertEqual(seqCache.currentPressureLabel, "critical")
    monitor.broadcast(.normal) // seq=2, normal
    XCTAssertEqual(seqCache.currentPressureLabel, "normal")
    XCTAssertEqual(log.snapshotStats().memoryPressure, "normal")
    // Re-applying stale seq=1 snapshot must be ignored!
    seqCache.handleSystemMemoryPressure(staleInitial)
    XCTAssertEqual(seqCache.currentPressureLabel, "normal", "Stale initial critical snapshot must not overwrite newer normal recovery")
    XCTAssertEqual(log.snapshotStats().memoryPressure, "normal")
  }

  /// Verifies WebP pressure mapping policy, inode replacement invalidation, concurrent parse coalescing, and directory isolation:
  /// - `.critical` decodes with ephemeral mapping (zero resident retention); `.warning` caps resident LRU to 2
  /// - Same-byte-length in-place file replacement invalidates stale `AnimatedWebPClip` re-map
  /// - 4 concurrent background `AnimatedWebPClip.cached` calls coalesce to 1 parse
  /// - Same-named directory in a higher-priority pack does not shadow a regular file in a lower-priority pack
  /// - `staticPixels` isolates identical relative names across distinct `baseDirectories`
  func testWebPPressureMappingPolicyFileIdentityReplacementParseCoalescingAndDirectoryIsolation() throws {
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("WebPHardeningR3-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer {
      AnimatedWebPClip.setPressureLevelOverrideForTesting(nil)
      try? FileManager.default.removeItem(at: tmpDir)
    }

    // 1. R2-06: `.critical` never retains resident mapping; `.warning` caps resident mappings at 2.
    let root = try XCTUnwrap(AppRuntimeBootstrap.locateBuiltInPackDirectory())
    let names = ["clips/walk_normal_34.webp", "clips/sit_ledge_chin.webp", "clips/pose_kungfu.webp", "clips/t_idle_to_strut_60.webp"]
    AnimatedWebPClip.clearSharedCache()
    let gen = AnimatedWebPClip.clearGeneration
    let clips = try names.map { try XCTUnwrap(AnimatedWebPClip.cached(url: root.appendingPathComponent("images/\($0)"), generation: gen)) }

    AnimatedWebPClip.setPressureLevelOverrideForTesting(2) // .critical
    for c in clips {
      XCTAssertNotNil(c.decodeCGImage(at: 0, maxDimension: 384))
      XCTAssertFalse(c.hasResidentLazyMappingForTesting, "Under .critical pressure, decode must use ephemeral mapping")
    }
    AnimatedWebPClip.setPressureLevelOverrideForTesting(1) // .warning (max 2 resident)
    for c in clips {
      XCTAssertNotNil(c.decodeCGImage(at: 0, maxDimension: 384))
    }
    XCTAssertLessThanOrEqual(clips.filter(\.hasResidentLazyMappingForTesting).count, 2,
                             "Under .warning pressure, active lazy mappings must be capped at 2")
    AnimatedWebPClip.setPressureLevelOverrideForTesting(nil)
    AnimatedWebPClip.releaseDormantMappings()
    XCTAssertEqual(clips.filter(\.hasResidentLazyMappingForTesting).count, 0)

    // 2. R2-07: Same-byte-length in-place replacement invalidates stale clip re-map.
    let srcURL = try url("mvp")
    let copyURL = tmpDir.appendingPathComponent("replaceable.webp")
    try FileManager.default.copyItem(at: srcURL, to: copyURL)
    AnimatedWebPClip.clearSharedCache()
    let staleClip = try XCTUnwrap(AnimatedWebPClip.cached(url: copyURL))
    XCTAssertFalse(staleClip.hasResidentLazyMappingForTesting)
    // Atomically replace at exact same path with exact same byte length (new inode + modified bytes!).
    let originalBytes = try Data(contentsOf: copyURL)
    let replacementTemp = tmpDir.appendingPathComponent("replacement.tmp")
    var mutated = originalBytes
    mutated[mutated.count - 1] ^= 0xFF
    try mutated.write(to: replacementTemp)
    _ = try FileManager.default.replaceItemAt(copyURL, withItemAt: replacementTemp)
    XCTAssertEqual(try Data(contentsOf: copyURL).count, originalBytes.count)
    XCTAssertNil(staleClip.decodeCGImage(at: 0, maxDimension: 384),
                 "Stale clip must refuse to decode replaced file even when byte count is identical")

    // 3. R2-11: 4 concurrent background cold parses coalesce to 1 parse and 1 identity.
    let kpopURL = try url("kpop_sync")
    AnimatedWebPClip.clearSharedCache()
    AnimatedWebPClip.resetColdParseCountForTesting()
    let kpopGen = AnimatedWebPClip.clearGeneration
    let resultsLock = OSAllocatedUnfairLock(initialState: [AnimatedWebPClip]())
    let group = DispatchGroup()
    for _ in 0..<4 {
      group.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        if let c = AnimatedWebPClip.cached(url: kpopURL, generation: kpopGen) {
          resultsLock.withLock { $0.append(c) }
        }
        group.leave()
      }
    }
    XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
    let results = resultsLock.withLock { $0 }
    XCTAssertEqual(results.count, 4)
    XCTAssertEqual(AnimatedWebPClip.coldParseCountForTesting, 1, "Concurrent cold background parses must coalesce to 1")
    for c in results { XCTAssertTrue(c === results[0]) }

    // 4. R2-12 & R2-08: Same-named directory in higher-priority pack does not shadow real file; staticPixels isolates directories.
    let dirHigh = tmpDir.appendingPathComponent("pack_high", isDirectory: true)
    let dirLow = tmpDir.appendingPathComponent("pack_low", isDirectory: true)
    try FileManager.default.createDirectory(at: dirHigh.appendingPathComponent("images/shared.png"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirLow.appendingPathComponent("images"), withIntermediateDirectories: true)
    let lowFile = dirLow.appendingPathComponent("images/shared.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: lowFile)
    let canonical = [dirHigh, dirLow].map(PackPathSecurity.canonicalRootDirectory)
    let resolved = PackPathSecurity.resolveRegularVisualFile(named: "shared.png", inCanonicalDirectories: canonical)
    XCTAssertEqual(resolved?.standardizedFileURL.resolvingSymlinksInPath(), lowFile.standardizedFileURL.resolvingSymlinksInPath())

    // Static asset cache isolation across two distinct directories containing the same relative filename.
    let dirAlt = tmpDir.appendingPathComponent("pack_alt", isDirectory: true)
    try FileManager.default.createDirectory(at: dirAlt.appendingPathComponent("images"), withIntermediateDirectories: true)
    let altFile = dirAlt.appendingPathComponent("images/shared.png")
    try Data([0x89, 0x50, 0x4E, 0x47, 0x0D]).write(to: altFile)
    let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196))
    let reqLow = try XCTUnwrap(view.playback.staticPixels("shared.png", directories: [dirLow]))
    let reqAlt = try XCTUnwrap(view.playback.staticPixels("shared.png", directories: [dirAlt]))
    XCTAssertNotEqual(reqLow.key.assetIdentity, reqAlt.key.assetIdentity,
                      "staticPixels must isolate identical relative filenames across different baseDirectories")
  }

  /// Verifies runtime prewarm lifecycle deduplication, pressure deferral, and stop teardown safety:
  /// - `start()` launches prewarm ONCE (no duplicate launch)
  /// - `.warning` defers >5 MiB batch (Batch 1), and `.normal` recovery automatically catches up Batch 1
  /// - `stop()` disarms prewarm BEFORE plugin deactivation so teardown cannot resurrect prewarm
  func testRuntimePrewarmLifecycleDeduplicatesStartDefersLargeBatchOnPressureAndPreventsStopResurrection() async throws {
    let monitor = SystemMemoryPressureMonitor.makeForTesting()
    monitor.broadcast(.warning) // Start under `.warning` pressure so Batch 1 (>5 MiB) is deferred!
    AnimatedWebPClip.clearSharedCache()

    let runtime = AppRuntimeBootstrap(forDiagnostics: true, enableActiveFormPrewarm: true, pressureMonitor: monitor)
    runtime.start()
    runtime.floatingStage.setActive(true)

    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    let dirs = runtime.kernel.packRegistry.prioritizedAssetDirectories

    // Wait for Batch 0 (`walk_normal_34.webp`) AND `onCompleted(deferredLargeBatch: true)`.
    let deadline1 = ContinuousClock.now + .seconds(10)
    while (!view.playback.hasCachedAnimatedClipForTesting(named: "clips/walk_normal_34.webp", baseDirectories: dirs)
           || !runtime.hasDeferredLargeBatchForTesting),
          ContinuousClock.now < deadline1 {
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertEqual(runtime.prewarmLaunchCountForTesting, 1, "start() must launch exactly one coalesced prewarm pass")
    XCTAssertTrue(view.playback.hasCachedAnimatedClipForTesting(named: "clips/walk_normal_34.webp", baseDirectories: dirs))
    XCTAssertFalse(view.playback.hasCachedAnimatedClipForTesting(named: "clips/performances/mvp.webp", baseDirectories: dirs),
                   ">5 MiB mvp.webp must be deferred while under .warning pressure")
    XCTAssertTrue(runtime.hasDeferredLargeBatchForTesting)

    // Recovering to `.normal` must automatically catch up Batch 1 (`mvp.webp`)!
    monitor.broadcast(.normal)
    let deadline2 = ContinuousClock.now + .seconds(10)
    while (!view.playback.hasCachedAnimatedClipForTesting(named: "clips/performances/mvp.webp", baseDirectories: dirs)
           || runtime.hasDeferredLargeBatchForTesting),
          ContinuousClock.now < deadline2 {
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertTrue(view.playback.hasCachedAnimatedClipForTesting(named: "clips/performances/mvp.webp", baseDirectories: dirs),
                  "Normal recovery must automatically prewarm deferred >5 MiB Batch 1 clips")
    XCTAssertFalse(runtime.hasDeferredLargeBatchForTesting)
    XCTAssertEqual(runtime.prewarmLaunchCountForTesting, 2)

    // Stopping runtime must disarm prewarm BEFORE `capabilityRegistry.deactivateAll()`, preventing resurrection!
    let launchesBeforeStop = runtime.prewarmLaunchCountForTesting
    runtime.stop()
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(runtime.prewarmLaunchCountForTesting, launchesBeforeStop,
                   "stop() plugin deactivation must never resurrect prewarm")
  }

  /// Verifies that dynamically enabling `buffer_charge` at runtime runs
  /// prewarm AFTER `activate()` finishes calling `installOverlay(...)`, so vortex overlays are prewarmed.
  func testRuntimePluginActivationPrewarmsRegisteredOverlayAssetURIs() async throws {
    let monitor = SystemMemoryPressureMonitor.makeForTesting()
    AnimatedWebPClip.setPressureLevelOverrideForTesting(0)
    defer { AnimatedWebPClip.setPressureLevelOverrideForTesting(nil) }
    let runtime = AppRuntimeBootstrap(forDiagnostics: true, enableActiveFormPrewarm: true, pressureMonitor: monitor)
    defer { runtime.stop() }
    runtime.start()
    runtime.floatingStage.setActive(true)
    // Disable then re-enable `buffer_charge` dynamically at runtime.
    runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.bufferCharge, enabled: false)
    XCTAssertFalse(runtime.floatingStage.playbackEvents.registeredEffectAssetURIs.contains("plugin://buffer_charge/clips/buffer_vortex_swallow.webp"))
    runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.bufferCharge, enabled: true)
    XCTAssertTrue(runtime.floatingStage.playbackEvents.registeredEffectAssetURIs.contains("plugin://buffer_charge/clips/buffer_vortex_swallow.webp"))

    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    let dirs = runtime.kernel.packRegistry.prioritizedAssetDirectories
    let deadline = ContinuousClock.now + .seconds(5)
    while !view.playback.hasCachedAnimatedClipForTesting(
      named: "plugin://buffer_charge/clips/buffer_vortex_swallow.webp", baseDirectories: dirs
    ), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(view.playback.hasCachedAnimatedClipForTesting(
      named: "plugin://buffer_charge/clips/buffer_vortex_swallow.webp", baseDirectories: dirs
    ), "Dynamic plugin activation must prewarm registered overlay URIs after installOverlay")
  }
}
