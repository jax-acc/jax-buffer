import Foundation
@testable import JaxBufferApp
import XCTest

@MainActor
final class PerfLoggerInstrumentationTests: XCTestCase {
  private func makeLogger(interval: TimeInterval = .infinity) throws -> PetPerfLogger {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let resources = directory.appendingPathComponent("Resources")
    try FileManager.default.createDirectory(
      at: resources.appendingPathComponent("pack"), withIntermediateDirectories: true
    )
    try Data("abc".utf8).write(to: resources.appendingPathComponent("pack/nested.bin"))
    let logger = PetPerfLogger(
      logURL: directory.appendingPathComponent("perf.log"),
      resourceRoot: resources,
      summaryIntervalSeconds: interval
    )
    addTeardownBlock {
      logger.flushSynchronouslyForTesting()
      try FileManager.default.removeItem(at: directory)
    }
    return logger
  }

  private func lines(_ logger: PetPerfLogger) throws -> [String] {
    logger.flushSynchronouslyForTesting()
    return try String(contentsOf: logger.logURL, encoding: .utf8).split(separator: "\n").map(String.init)
  }

  private func tick(_ logger: PetPerfLogger, ms: Double, jump: Int = 1) {
    logger.recordFrameTick(
      totalMs: ms, advanceMs: 0, decodeMs: 0, gpuSyncMs: 0, silhouetteMs: 0, cursorMs: 0,
      intent: "walk.normal", clip: "walk.webp", frameIndex: 5, frameJump: jump, cadenceHz: 60
    )
  }

  func testSessionHeaderPrecedesEventsAndIdentifiesResources() throws {
    let logger = try makeLogger()
    logger.recordMenuAction(kind: "OPEN", target: "L1", ms: 0)
    let log = try lines(logger)
    XCTAssertEqual(log.count, 2)
    let header = try XCTUnwrap(log.first)
    XCTAssertTrue(header.contains("SESSION.START"))
    #if DEBUG
    XCTAssertTrue(header.contains("build=debug"))
    #else
    XCTAssertTrue(header.contains("build=release"))
    #endif
    // Independently computed SHA256 of "pack/nested.bin", NUL, and the SHA256 bytes of "abc".
    XCTAssertTrue(header.contains("resourceFingerprint=9aa1bb37c21e773694b59cca7808f8dee8713de2b537d24c5b485a86dc97e977"))
    XCTAssertNotNil(header.range(of: #"refreshHz=(?:[0-9]+(?:\.[0-9]+)?|unavailable) "#, options: .regularExpression))
    XCTAssertNotNil(header.range(of: #"audioOutput=".+?" args="#, options: .regularExpression))
    XCTAssertTrue(log.last?.contains("MENU.OPEN") == true)
  }

  func testSessionHardwareDistinguishesDisplayModeFromMaximumAndEscapesDeviceNames() {
    XCTAssertEqual(
      PetPerfLogger.hardwareDetails(modeHz: 59.94, maximumHz: 120, audioOutput: "USB \"Studio\"\nOutput"),
      #"refreshHz=59.940 refreshSource=mode audioOutput="USB \"Studio\"\nOutput""#
    )
    XCTAssertEqual(
      PetPerfLogger.hardwareDetails(modeHz: 0, maximumHz: 120, audioOutput: "内建扬声器"),
      #"refreshHz=120 refreshSource=maximum audioOutput="内建扬声器""#
    )
    XCTAssertEqual(
      PetPerfLogger.hardwareDetails(modeHz: nil, maximumHz: nil, audioOutput: nil),
      #"refreshHz=unavailable refreshSource=unavailable audioOutput="unavailable""#
    )
  }

  func testFingerprintIgnoresLocationAndCreationOrderButDetectsSameSizeChangesAndRenames() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let a = directory.appendingPathComponent("A")
    let b = directory.appendingPathComponent("B")
    let paths = ["z.txt", "pack/一.bin"]
    for root in [a, b] {
      try FileManager.default.createDirectory(at: root.appendingPathComponent("pack"), withIntermediateDirectories: true)
      for path in (root == a ? paths : Array(paths.reversed())) {
        try Data(path.utf8).write(to: root.appendingPathComponent(path))
      }
    }
    let original = try PetPerfLogger.resourceFingerprint(at: a)
    XCTAssertEqual(original, try PetPerfLogger.resourceFingerprint(at: b))
    let file = b.appendingPathComponent("pack/一.bin")
    try Data("pack/二.bin".utf8).write(to: file)
    XCTAssertNotEqual(original, try PetPerfLogger.resourceFingerprint(at: b))
    try Data("pack/一.bin".utf8).write(to: file)
    XCTAssertEqual(original, try PetPerfLogger.resourceFingerprint(at: b))
    try FileManager.default.moveItem(at: file, to: b.appendingPathComponent("pack/二.bin"))
    XCTAssertNotEqual(original, try PetPerfLogger.resourceFingerprint(at: b))
    XCTAssertThrowsError(try PetPerfLogger.resourceFingerprint(at: file))
  }

  func testMainCallsAreUnthresholdedAndSurviveSummaryUntilReset() async throws {
    let logger = try makeLogger()
    logger.recordAudioStart(file: "quiet.wav", cached: true, ms: 0, isDance: false)
    logger.recordAudioHardwareCall()
    await Task.detached {
      logger.recordAudioStart(file: "worker.wav", cached: false, ms: 0, isDance: false)
      logger.recordAudioHardwareCall()
    }.value
    logger.recordClipOpen(
      name: "a.webp", frames: 2, bytes: 42, fastRandomAccess: true, ms: 0, cacheHit: false, onMainThread: true
    )
    for onMain in [true, false] {
      for hit in [true, false] {
        logger.recordWebPDecode(
          clip: "a.webp", frameIndex: 0, ms: 0, cacheHit: hit, onMainThread: onMain, hasPatch: false
        )
      }
      logger.recordWindowListIPC(caller: "query", ms: 0, windowCount: 0, onMainThread: onMain)
    }
    let stats = logger.snapshotStats()
    XCTAssertEqual(stats.mainAudioHwCalls, 2)
    XCTAssertEqual(stats.mainColdDecodeCalls, 1)
    XCTAssertEqual(stats.mainWindowIPCCalls, 1)
    XCTAssertEqual(stats.decodeHits, 2)
    XCTAssertEqual(stats.decodeMisses, 2)
    XCTAssertEqual(stats.mainThreadDecodeMisses, 1)
    XCTAssertEqual(stats.mainThreadWindowListIPCs, 1)
    XCTAssertEqual(stats.backgroundWindowListIPCs, 1)
    logger.flushSummaryNow()
    logger.flushSummaryNow()
    XCTAssertEqual(logger.snapshotMainThreadCalls(), stats.mainCalls)
    XCTAssertEqual(logger.snapshotStats().mainThreadDecodeMisses, 0)
    let log = try lines(logger)
    XCTAssertFalse(log.contains { $0.contains("HITCH.") })
    XCTAssertEqual(log.filter { $0.contains("SUMMARY") }.count, 1)
    XCTAssertTrue(log.last?.contains("mainAudioHwCalls=2 mainColdDecodeCalls=1 mainWindowIPCCalls=1") == true)

    logger.resetForTesting(logURL: logger.logURL.deletingLastPathComponent().appendingPathComponent("fresh.log"))
    XCTAssertEqual(logger.snapshotMainThreadCalls(), PetPerfLogger.MainThreadCalls())
    let fresh = try lines(logger)
    XCTAssertEqual(fresh.count, 1)
    XCTAssertTrue(fresh.first?.contains("SESSION.START") == true)
  }

  func testAudioDispatchSeparatesHardwareFromHandoffAndIncludesFailures() throws {
    let logger = try makeLogger()
    logger.recordAudioDispatch(
      file: "step.wav", channel: "foley", isDance: false, mainDispatchMs: 0.025, backendPrepareMs: 0.005,
      cached: true, succeeded: true
    )
    logger.recordAudioDispatch(
      file: "sip.wav", channel: "plugin", isDance: false, mainDispatchMs: 1.125, backendPrepareMs: 0,
      cached: false, succeeded: false
    )
    logger.recordAudioDispatch(
      file: "dance.m4a", channel: "music", isDance: true, mainDispatchMs: 0.002, backendPrepareMs: 91.25,
      cached: true, succeeded: true
    )
    let stats = logger.snapshotStats()
    XCTAssertEqual(stats.audioDispatches, 3)
    XCTAssertEqual(stats.mainAudioHwCalls, 0)
    XCTAssertEqual(stats.maxAudioMainDispatchMs, 1.125)
    XCTAssertEqual(stats.maxAudioBackendPrepareMs, 91.25)
    logger.flushSummaryNow()
    let log = try lines(logger)
    XCTAssertEqual(log.filter { $0.contains("AUDIO.DISPATCH") }.count, 3)
    XCTAssertTrue(log.contains { $0.contains("file=step.wav channel=foley dance=0 mainDispatchMs=0.025 backendPrepareMs=0.005") })
    XCTAssertTrue(log.contains { $0.contains("channel=plugin") && $0.contains("cached=0 succeeded=0") })
    XCTAssertTrue(log.contains { $0.contains("channel=music dance=1") && $0.contains("cached=1 succeeded=1") })
    XCTAssertTrue(log.contains { $0.contains("SUMMARY") && $0.contains("audio(n=3 mainHw=0 dispatchMax=1.125 prepareMax=91.250)") })
  }

  func testAsyncStagesKeepAllTimestampsAndSeparateQueueExecutionAndMainWait() throws {
    let logger = try makeLogger()
    logger.recordAsyncStageTimestamps(
      kind: "window", id: "preview-7", requestCreated: 4, queueEnqueued: 4.001, executionStarted: 4.501,
      completed: 4.503, mainReceived: 4.55, applied: 4.553
    )
    logger.recordAsyncStageTimestamps(
      kind: "decode", id: UInt64.max, requestCreated: 10, queueEnqueued: 10, executionStarted: 10,
      completed: 10, mainReceived: 10, applied: 10, discarded: true
    )
    logger.recordAsyncStageTimestamps(
      kind: "audio", id: UUID(), requestCreated: 0, queueEnqueued: 0, executionStarted: 1,
      completed: 0, mainReceived: 0, applied: 0
    )
    XCTAssertEqual(logger.snapshotStats().asyncStageCount, 2)
    XCTAssertEqual(logger.snapshotStats().maxQueueWaitMs, 500, accuracy: 0.000001)
    logger.flushSummaryNow()
    let log = try lines(logger)
    let window = try XCTUnwrap(log.first { $0.contains("ASYNC.STAGES") && $0.contains("id=preview-7") })
    XCTAssertTrue(window.contains("kind=window"))
    XCTAssertTrue(window.contains("requestCreated=4.000000 queueEnqueued=4.001000 executionStarted=4.501000"))
    XCTAssertTrue(window.contains("completed=4.503000 mainReceived=4.550000 applied=4.553000 discarded=0"))
    XCTAssertTrue(window.contains("enqueueMs=1.000 queueWaitMs=500.000 executionMs=2.000"))
    XCTAssertTrue(window.contains("mainWaitMs=47.000 applyMs=3.000 totalMs=553.000"))
    XCTAssertTrue(log.contains { $0.contains("kind=decode id=\(UInt64.max)") && $0.contains("discarded=1") })
    XCTAssertTrue(log.contains { $0.contains("ASYNC.INVALID") && $0.contains("kind=audio") })
    XCTAssertTrue(log.contains { $0.contains("async(n=2 queueWaitMax=500.000)") })
  }

  func testTransitionEntryAndLayerCommitDoNotDoubleCountHandoffsOrDisplayIntervals() throws {
    let logger = try makeLogger()
    logger.recordTransitionHandoff(
      from: "idle", to: "walk", segmentCount: 2, firstClip: "enter.webp", clipOpenMs: 1,
      firstFrameDecodeMs: 2, firstFrameCacheHit: false, gpuSyncMs: 0, totalMs: 194.77
    )
    logger.recordTransitionGPUCommit(intent: "walk", generation: UInt64.max, gpuSyncMs: 60.75)
    logger.recordMultiStageEntry(
      intent: "walk", stageIndex: 0, frameIndex: 0, foleyMs: 170.25, bubbleMs: 20.97, totalMs: 191.22
    )
    logger.recordMultiStageEntry(intent: "walk", stageIndex: 1, foleyMs: 0, bubbleMs: 0.125)
    logger.recordSegmentBoundary(
      fromClip: "enter.webp", toClip: "walk.webp", frameIndex: 0, decodeMs: 0, cacheHit: true, audioMs: 0, totalMs: 1
    )
    let stats = logger.snapshotStats()
    XCTAssertEqual(stats.transitionCount, 1)
    XCTAssertEqual(stats.maxTransitionMs, 194.77)
    XCTAssertEqual(stats.segmentHandoffCacheHits, 1)
    XCTAssertEqual(stats.transitionGPUCommits, 1)
    XCTAssertEqual(stats.maxTransitionGPUSyncMs, 60.75)
    XCTAssertEqual(stats.multiStageEntries, 2)
    XCTAssertEqual(stats.maxFoleyMs, 170.25)
    XCTAssertEqual(stats.maxBubbleMs, 20.97)
    XCTAssertEqual(stats.displayIntervalCount, 0)
    XCTAssertEqual(stats.hitches50Ms, 0)
    logger.flushSummaryNow()
    let log = try lines(logger)
    XCTAssertTrue(log.contains { $0.contains("HITCH.TRANSITION") && $0.contains("total=194.77ms") })
    XCTAssertTrue(log.contains { $0.contains("TRANSITION.GPU") && $0.contains("generation=\(UInt64.max) gpuSyncMs=60.750") })
    XCTAssertTrue(log.contains { $0.contains("MULTISTAGE.ENTRY") && $0.contains("stage=0 foleyMs=170.250 bubbleMs=20.970 f=0 totalMs=191.220") })
    XCTAssertTrue(log.contains { $0.contains("HANDOFF.SEAM") })
    XCTAssertTrue(log.contains { $0.contains("transitionGPU(n=1 max=60.750) entry(n=2 foleyMax=170.250 bubbleMax=20.970)") })
  }

  func testDisplayThresholdsAreInclusiveCumulativeAndIndependentOfCPUTicks() throws {
    let logger = try makeLogger()
    for ms in [Double.nan, .infinity, -1, 0, 16.669, 16.67, 33.329, 33.33, 49.999, 50, 102] {
      logger.recordDisplayInterval(ms: ms)
    }
    let stats = logger.snapshotStats()
    XCTAssertEqual(stats.displayIntervalCount, 7)
    XCTAssertEqual(stats.displayHitches16Ms, 6)
    XCTAssertEqual(stats.displayHitches33Ms, 4)
    XCTAssertEqual(stats.displayHitches50Ms, 2)
    XCTAssertEqual(stats.tickCount, 0)
    XCTAssertEqual(stats.hitches16Ms, 0)
    logger.flushSummaryNow()
    XCTAssertTrue(try lines(logger).contains { $0.contains("display(n=7 16.67=6 33.33=4 50=2)") })
    tick(logger, ms: 55, jump: 4)
    let next = logger.snapshotStats()
    XCTAssertEqual(next.displayIntervalCount, 0)
    XCTAssertEqual(next.displayHitches16Ms, 0)
    XCTAssertEqual(next.displayHitches33Ms, 0)
    XCTAssertEqual(next.displayHitches50Ms, 0)
    XCTAssertEqual(next.hitches50Ms, 1)
    XCTAssertEqual(next.droppedFrames, 3)
  }

  func testSilhouetteBuildsCountActualThreadAndDoNotRecountLateDiscards() async throws {
    let logger = try makeLogger()
    logger.recordSilhouetteBuild(frameKey: "old-main", ms: 0, dim: 10, cacheSize: 5)
    await Task.detached {
      logger.recordSilhouetteBuild(frameKey: "old-bg", ms: 0.5, dim: 10, cacheSize: 5)
    }.value
    logger.recordSilhouetteDiscard()
    logger.recordSilhouetteBuild(
      frameKey: "discard", ms: 4.25, dim: 10, cacheSize: 5, onMainThread: false, discarded: true
    )
    let stats = logger.snapshotStats()
    XCTAssertEqual(stats.silhouetteBuilds, 3)
    XCTAssertEqual(stats.mainThreadSilhouetteBuilds, 1)
    XCTAssertEqual(stats.backgroundSilhouetteBuilds, 2)
    XCTAssertEqual(stats.silhouetteDiscards, 2)
    XCTAssertEqual(stats.maxSilhouetteMs, 4.25)
    logger.flushSummaryNow()
    let log = try lines(logger)
    XCTAssertTrue(log.contains { $0.contains("HITCH.SILHOUETTE") && $0.contains("onMain=0 discarded=1") })
    XCTAssertTrue(log.contains { $0.contains("sil(n=3 max=4.25)") && $0.contains("silhouette(main=1 bg=2 discarded=2)") })
    XCTAssertEqual(logger.snapshotStats().silhouetteBuilds, 0)
    XCTAssertEqual(logger.snapshotStats().silhouetteDiscards, 0)
  }

  func testManualSummaryUsesClosedWindowP95AndKeepsLegacyTelemetry() throws {
    let logger = try makeLogger()
    for sample in (1...20).reversed() { tick(logger, ms: Double(sample)) }
    logger.recordMenuAction(kind: "L2_SWITCH", target: "test", ms: 8, waitMs: 10, detail: "warm=1")
    logger.recordMainThreadTask(kind: "menu", ms: 7)
    logger.recordMouseEvent(earlyOut: true)
    logger.recordCursorRectInvalidation(reason: "changed", bandCount: 3, ms: 3)
    let before = logger.snapshotStats()
    XCTAssertEqual(before.tickCount, 20)
    XCTAssertEqual(before.avgTickMs, 10.5)
    XCTAssertEqual(before.p95TickMs, 19)
    XCTAssertEqual(before.maxTickMs, 20)
    XCTAssertEqual(before.menuHitches, 1)
    XCTAssertEqual(before.mouseEventsEarlyOut, 1)
    XCTAssertEqual(before.cursorInvalidations, 1)
    logger.flushSummaryNow()
    XCTAssertEqual(logger.snapshotStats().p95TickMs, 0)
    tick(logger, ms: 0.25)
    XCTAssertEqual(logger.snapshotStats().p95TickMs, 0.25)
    logger.flushSummaryNow()
    let log = try lines(logger)
    let summaries = log.filter { $0.contains("SUMMARY") }
    XCTAssertEqual(summaries.count, 2)
    XCTAssertTrue(summaries.first?.contains("tick(avg=10.50 p95=19.00 max=20.00)") == true)
    XCTAssertTrue(summaries.first?.contains("menu(n=1 max=8.0 h=1)") == true)
    XCTAssertTrue(summaries.last?.contains("tick(avg=0.25 p95=0.25 max=0.25)") == true)
    XCTAssertTrue(summaries.allSatisfy { $0.contains("rss=") && $0.contains("MB") })
    XCTAssertTrue(log.contains { $0.contains("HITCH.MAIN") })
    XCTAssertTrue(log.contains { $0.contains("HITCH.CURSOR") })
  }

  func testAutomaticCutPreservesSessionCountsAndOnlyIncludesTheClosingTickOnce() throws {
    let logger = try makeLogger(interval: 0)
    for index in 1...3 {
      logger.recordAudioHardwareCall(onMainThread: true)
      logger.recordWebPDecode(clip: "a", frameIndex: index, ms: 0, cacheHit: false, onMainThread: true, hasPatch: false)
      logger.recordWindowListIPC(caller: "query", ms: 0, windowCount: 0, onMainThread: true)
      tick(logger, ms: Double(index))
      XCTAssertEqual(logger.snapshotStats().tickCount, 0)
      XCTAssertEqual(logger.snapshotMainThreadCalls().mainWindowIPCCalls, index)
    }
    logger.flushSummaryNow()
    let summaries = try lines(logger).filter { $0.contains("SUMMARY") }
    XCTAssertEqual(summaries.count, 3)
    for (index, summary) in zip(1...3, summaries) {
      XCTAssertTrue(summary.contains("p95=\(index).00"))
      XCTAssertTrue(summary.contains("mainAudioHwCalls=\(index) mainColdDecodeCalls=\(index) mainWindowIPCCalls=\(index)"))
      XCTAssertTrue(summary.contains("miss=1 mainMiss=1"))
    }
  }

  func testConcurrentRecordingAndCutsKeepExactTotalsDespiteHitchRateLimit() throws {
    let logger = try makeLogger()
    let workers = 8
    let perWorker = 100
    DispatchQueue.concurrentPerform(iterations: workers) { _ in
      for i in 0..<perWorker {
        logger.recordAudioHardwareCall(onMainThread: true)
        logger.recordWebPDecode(
          clip: "x", frameIndex: i, ms: 5, cacheHit: false, onMainThread: true, hasPatch: false
        )
        logger.recordWindowListIPC(caller: "x", ms: 5, windowCount: 0, onMainThread: true)
        if i.isMultiple(of: 25) {
          _ = logger.snapshotStats()
          logger.flushSummaryNow()
        }
      }
    }
    logger.flushSummaryNow()
    let calls = logger.snapshotMainThreadCalls()
    XCTAssertEqual(calls.mainAudioHwCalls, workers * perWorker)
    XCTAssertEqual(calls.mainColdDecodeCalls, workers * perWorker)
    XCTAssertEqual(calls.mainWindowIPCCalls, workers * perWorker)
    let log = try lines(logger)
    let summaries = log.filter { $0.contains("SUMMARY") }
    func sum(_ field: String) throws -> Int {
      try summaries.reduce(0) { total, line in
        let start = try XCTUnwrap(line.range(of: field)?.upperBound)
        return total + (try XCTUnwrap(Int(line[start...].prefix(while: \.isNumber))))
      }
    }
    XCTAssertEqual(try sum("mainHw="), workers * perWorker)
    XCTAssertEqual(try sum("mainMiss="), workers * perWorker)
    XCTAssertEqual(try sum("ipc(main="), workers * perWorker)
    XCTAssertLessThan(log.filter { $0.contains("HITCH.") }.count, 2 * workers * perWorker)
  }

  func testPassiveExternalWindowStagesAreRateLimitedPerSummaryWindowWhileSlowAndDiscardedAlwaysLog() throws {
    let logger = try makeLogger()
    for i in 1...4 {
      logger.recordAsyncStageTimestamps(
        kind: "activeExternalWindow", id: "fast-\(i)",
        requestCreated: Double(i), queueEnqueued: Double(i), executionStarted: Double(i),
        completed: Double(i) + 0.002, mainReceived: Double(i) + 0.002, applied: Double(i) + 0.003
      )
    }
    logger.recordAsyncStageTimestamps(
      kind: "activeExternalWindow", id: "slow",
      requestCreated: 10, queueEnqueued: 10, executionStarted: 10,
      completed: 10.025, mainReceived: 10.025, applied: 10.026
    )
    logger.recordAsyncStageTimestamps(
      kind: "activeExternalWindow", id: "stale",
      requestCreated: 11, queueEnqueued: 11, executionStarted: 11,
      completed: 11.001, mainReceived: 11.001, applied: 11.001, discarded: true
    )
    XCTAssertEqual(logger.snapshotStats().asyncStageCount, 6)
    logger.flushSummaryNow()
    logger.recordAsyncStageTimestamps(
      kind: "activeExternalWindow", id: "next-window",
      requestCreated: 20, queueEnqueued: 20, executionStarted: 20,
      completed: 20.001, mainReceived: 20.001, applied: 20.002
    )
    let stages = try lines(logger).filter { $0.contains("ASYNC.STAGES") && $0.contains("kind=activeExternalWindow") }
    XCTAssertEqual(stages.count, 4)
    XCTAssertTrue(stages.contains { $0.contains("id=fast-1") })
    XCTAssertFalse(stages.contains { $0.contains("id=fast-2") })
    XCTAssertTrue(stages.contains { $0.contains("id=slow") })
    XCTAssertTrue(stages.contains { $0.contains("id=stale") })
    XCTAssertTrue(stages.contains { $0.contains("id=next-window") })
  }

  func testMemoryPressureAggregatesAcrossCachesWithoutInterleavedFlipAndSeparatesCacheCounters() throws {
    let logger = try makeLogger()
    XCTAssertEqual(logger.snapshotStats().memoryPressure, "normal")
    XCTAssertEqual(logger.snapshotStats().memoryPressureTransitions, 0)

    let cacheA = UUID(), cacheB = UUID()
    // Both caches enter warning -> aggregate transitions once (normal -> warning).
    logger.recordMemoryPressure(
      cacheId: cacheA, cacheLabel: "primary", from: "normal", to: "warning", evictedCount: 12, cancelledJobs: 3,
      bytesBefore: 16 * 1024 * 1024, bytesAfter: 2 * 1024 * 1024,
      reservedBefore: 4 * 1024 * 1024, reservedAfter: 1 * 1024 * 1024, heldBytes: 1 * 1024 * 1024,
      effectiveBudget: 24 * 1024 * 1024, lookaheadCap: 4
    )
    logger.recordMemoryPressure(
      cacheId: cacheB, cacheLabel: "parasite", from: "normal", to: "warning", evictedCount: 0, cancelledJobs: 0,
      bytesBefore: 0, bytesAfter: 0,
      effectiveBudget: 24 * 1024 * 1024, lookaheadCap: 4
    )
    XCTAssertEqual(logger.snapshotStats().memoryPressure, "warning")
    XCTAssertEqual(logger.snapshotStats().memoryPressureTransitions, 1)

    // Interleaved recovery (Finding 07): A returns to normal while B is still warning -> aggregate MUST stay warning!
    logger.recordMemoryPressure(
      cacheId: cacheA, cacheLabel: "primary", from: "warning", to: "normal", evictedCount: 0,
      bytesBefore: 2 * 1024 * 1024, bytesAfter: 2 * 1024 * 1024,
      effectiveBudget: 48 * 1024 * 1024, lookaheadCap: nil
    )
    XCTAssertEqual(logger.snapshotStats().memoryPressure, "warning")
    XCTAssertEqual(logger.snapshotStats().memoryPressureTransitions, 1)

    // Repeated empty warning on B while still warning must NOT emit spurious `warning -> warning` spam!
    logger.recordMemoryPressure(
      cacheId: cacheB, cacheLabel: "parasite", from: "warning", to: "warning", evictedCount: 0,
      bytesBefore: 0, bytesAfter: 0,
      effectiveBudget: 24 * 1024 * 1024, lookaheadCap: 4
    )
    XCTAssertEqual(logger.snapshotStats().memoryPressure, "warning")
    XCTAssertEqual(logger.snapshotStats().memoryPressureTransitions, 1)

    // Separate display hits/joins/cold misses from prefetch decodes and committed frame skips (Finding 08).
    logger.recordCacheEvent(displayHit: 59, displayJoin: 2, displayColdMiss: 1, prefetchDecode: 64, prefetchRejected: 3, prefetchCancelled: 4)
    logger.recordCommittedFrame(skipped: 0)
    logger.recordCommittedFrame(skipped: 2)
    let beforeCut = logger.snapshotStats()
    XCTAssertEqual(beforeCut.displayCacheHits, 59)
    XCTAssertEqual(beforeCut.displayJoinedInflight, 2)
    XCTAssertEqual(beforeCut.displayColdMisses, 1)
    XCTAssertEqual(beforeCut.prefetchDecodes, 64)
    XCTAssertEqual(beforeCut.prefetchRejected, 3)
    XCTAssertEqual(beforeCut.prefetchCancelled, 4)
    XCTAssertEqual(beforeCut.committedFrames, 2)
    XCTAssertEqual(beforeCut.committedFrameSkips, 2)

    tick(logger, ms: 0.5)
    logger.flushSummaryNow()
    // Pressure state and cumulative transition count persist across summary cuts; window counters reset.
    XCTAssertEqual(logger.snapshotStats().memoryPressure, "warning")
    XCTAssertEqual(logger.snapshotStats().memoryPressureTransitions, 1)
    XCTAssertEqual(logger.snapshotStats().displayCacheHits, 0)

    // Now B recovers to normal -> aggregate transitions warning -> normal (tr=2).
    logger.recordMemoryPressure(
      cacheId: cacheB, cacheLabel: "parasite", from: "warning", to: "normal", evictedCount: 0,
      bytesBefore: 0, bytesAfter: 0,
      effectiveBudget: 48 * 1024 * 1024, lookaheadCap: nil
    )
    XCTAssertEqual(logger.snapshotStats().memoryPressure, "normal")
    XCTAssertEqual(logger.snapshotStats().memoryPressureTransitions, 2)
    tick(logger, ms: 0.4)
    logger.flushSummaryNow()

    let log = try lines(logger)
    let pressureLines = log.filter { $0.contains("CACHE.PRESSURE") }
    XCTAssertEqual(pressureLines.count, 2)
    XCTAssertTrue(pressureLines[0].contains("cache=primary normal -> warning evicted=12 cancelled=3 bytes=16.00MB->2.00MB reserved=4.00MB->1.00MB held=1.00MB budget=24.00MB lookaheadCap=4"))
    XCTAssertTrue(pressureLines[1].contains("cache=parasite warning -> normal") && pressureLines[1].contains("lookaheadCap=unbounded"))
    let summaries = log.filter { $0.contains("SUMMARY") }
    XCTAssertEqual(summaries.count, 2)
    XCTAssertTrue(summaries[0].contains("cache(dispHit=59 join=2 cold=1 dispRej=0 pre=64 promo=0 rej=3 can=4) commit(n=2 skip=2)"))
    XCTAssertTrue(summaries[0].contains("pressure=warning(tr=1)"))
    XCTAssertTrue(summaries[1].contains("pressure=normal(tr=2)"))
  }
}
