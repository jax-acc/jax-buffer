import AppKit
import CoreAudio
import CryptoKit
import Darwin
import Foundation
import os
import QuartzCore

/// Structured performance & hitch telemetry logger for Jax Buffer.
///
/// - Accumulates per-frame, transition-handoff, WebP decode, silhouette, cursor-rect, audio,
///   and WindowServer IPC timings under a short metrics lock, independently of file I/O.
/// - Emits a compact 5-second health summary plus immediate hitch/transition lines to
///   `~/Library/Logs/top.jaxcn.buffer/perf.log` on a dedicated `.utility` serial queue with a
///   persistent file handle and 2 MB log rotation.
public final class PetPerfLogger: Sendable {
  public static let shared = PetPerfLogger()

  /// Session totals survive both periodic and explicit SUMMARY cuts.
  public struct MainThreadCalls: Sendable, Equatable {
    public fileprivate(set) var mainAudioHwCalls = 0
    public fileprivate(set) var mainColdDecodeCalls = 0
    public fileprivate(set) var mainWindowIPCCalls = 0
  }

  public struct PerfSnapshot: Sendable, Equatable {
    public let mainCalls: MainThreadCalls
    public var mainAudioHwCalls: Int { mainCalls.mainAudioHwCalls }
    public var mainColdDecodeCalls: Int { mainCalls.mainColdDecodeCalls }
    public var mainWindowIPCCalls: Int { mainCalls.mainWindowIPCCalls }

    // All remaining metrics cover the current summary window.
    public let tickCount: Int
    public let avgTickMs: Double
    public let p95TickMs: Double
    public let maxTickMs: Double
    public let hitches16Ms: Int
    public let hitches33Ms: Int
    public let hitches50Ms: Int
    public let displayIntervalCount: Int
    public let displayHitches16Ms: Int
    public let displayHitches33Ms: Int
    public let displayHitches50Ms: Int
    public let droppedFrames: Int
    public let decodeHits: Int
    public let decodeMisses: Int
    public let mainThreadDecodeMisses: Int
    public let maxDecodeMs: Double
    public let displayCacheHits: Int
    public let displayJoinedInflight: Int
    public let displayColdMisses: Int
    public let displayRejected: Int
    public let prefetchDecodes: Int
    public let prefetchPromoted: Int
    public let prefetchRejected: Int
    public let prefetchCancelled: Int
    public let committedFrames: Int
    public let committedFrameSkips: Int
    public let silhouetteBuilds: Int
    public let mainThreadSilhouetteBuilds: Int
    public let backgroundSilhouetteBuilds: Int
    public let silhouetteDiscards: Int
    public let maxSilhouetteMs: Double
    public let cursorInvalidations: Int
    public let maxCursorMs: Double
    public let mainThreadWindowListIPCs: Int
    public let maxMainWindowListIPCMs: Double
    public let backgroundWindowListIPCs: Int
    public let maxBackgroundWindowListIPCMs: Double
    public let transitionCount: Int
    public let maxTransitionMs: Double
    public let transitionGPUCommits: Int
    public let maxTransitionGPUSyncMs: Double
    public let multiStageEntries: Int
    public let maxFoleyMs: Double
    public let maxBubbleMs: Double
    public let audioDispatches: Int
    public let maxAudioMainDispatchMs: Double
    public let maxAudioBackendPrepareMs: Double
    public let asyncStageCount: Int
    public let maxQueueWaitMs: Double
    public let segmentHandoffCount: Int
    public let segmentHandoffCacheHits: Int
    public let mouseEventsTotal: Int
    public let mouseEventsEarlyOut: Int
    public let menuSwitchCount: Int
    public let maxMenuSwitchMs: Double
    public let menuHitches: Int
    public let memoryPressure: String
    public let memoryPressureTransitions: Int
  }

  private struct WindowAccum: Sendable {
    var windowStart: CFTimeInterval = CACurrentMediaTime()
    var mainCalls = MainThreadCalls()
    var cachePressures: [UUID: Int] = [:]
    var memoryPressure: String = "normal"
    var memoryPressureTransitions: Int = 0
    var tickCount: Int = 0
    var tickSumMs: Double = 0
    var tickSamples: [Double] = []
    var maxTickMs: Double = 0
    var maxAdvanceMs: Double = 0
    var maxDecodeMs: Double = 0
    var maxGPUSyncMs: Double = 0
    var maxSilhouetteMs: Double = 0
    var maxCursorMs: Double = 0
    var hitches16: Int = 0
    var hitches33: Int = 0
    var hitches50: Int = 0
    var displayIntervalCount = 0
    var displayHitches16 = 0
    var displayHitches33 = 0
    var displayHitches50 = 0
    var droppedFrames: Int = 0

    var decodeHits: Int = 0
    var decodeMisses: Int = 0
    var mainThreadDecodeMisses: Int = 0
    var displayCacheHits: Int = 0
    var displayJoinedInflight: Int = 0
    var displayColdMisses: Int = 0
    var displayRejected: Int = 0
    var prefetchDecodes: Int = 0
    var prefetchPromoted: Int = 0
    var prefetchRejected: Int = 0
    var prefetchCancelled: Int = 0
    var committedFrames: Int = 0
    var committedFrameSkips: Int = 0
    var silhouetteBuilds: Int { mainThreadSilhouetteBuilds + backgroundSilhouetteBuilds }
    var mainThreadSilhouetteBuilds = 0
    var backgroundSilhouetteBuilds = 0
    var silhouetteDiscards = 0
    var cursorInvalidations: Int = 0

    var mainWindowListIPCs: Int = 0
    var maxMainWindowListIPCMs: Double = 0
    var bgWindowListIPCs: Int = 0
    var maxBgWindowListIPCMs: Double = 0

    var transitionCount: Int = 0
    var maxTransitionMs: Double = 0
    var transitionGPUCommits = 0
    var maxTransitionGPUSyncMs = 0.0
    var multiStageEntries = 0
    var maxFoleyMs = 0.0
    var maxBubbleMs = 0.0
    var mainAudioHwCalls = 0
    var audioDispatches = 0
    var maxAudioMainDispatchMs = 0.0
    var maxAudioBackendPrepareMs = 0.0
    var asyncStageCount = 0
    var maxQueueWaitMs = 0.0
    var loggedPassiveWindowStageInWindow = false
    var segmentHandoffCount: Int = 0
    var segmentHandoffCacheHits: Int = 0

    var mouseEventsTotal: Int = 0
    var mouseEventsEarlyOut: Int = 0

    var menuSwitchCount: Int = 0
    var maxMenuSwitchMs: Double = 0
    var menuHitches: Int = 0

    var lastIntent: String = "idle.front"
    var lastClip: String = "-"
    var lastCadenceHz: Double = 0

    var hitchRateWindowStart: CFTimeInterval = CACurrentMediaTime()
    var hitchLinesInSecond: Int = 0

    var hasSamples: Bool {
      tickCount > 0 || displayIntervalCount > 0 || decodeHits > 0 || decodeMisses > 0
        || displayCacheHits > 0 || displayJoinedInflight > 0 || displayColdMisses > 0
        || prefetchDecodes > 0 || prefetchRejected > 0 || prefetchCancelled > 0
        || committedFrames > 0 || committedFrameSkips > 0
        || silhouetteBuilds > 0 || silhouetteDiscards > 0 || cursorInvalidations > 0
        || mainWindowListIPCs > 0 || bgWindowListIPCs > 0 || transitionCount > 0
        || transitionGPUCommits > 0 || multiStageEntries > 0 || segmentHandoffCount > 0
        || mainAudioHwCalls > 0 || audioDispatches > 0 || asyncStageCount > 0
        || mouseEventsTotal > 0 || menuSwitchCount > 0
    }

    /// Transfer the samples by value. The next tick never mutates the old array.
    mutating func takeWindow(now: CFTimeInterval) -> WindowAccum {
      let closed = self
      self = WindowAccum(
        windowStart: now,
        mainCalls: closed.mainCalls,
        cachePressures: closed.cachePressures,
        memoryPressure: closed.memoryPressure,
        memoryPressureTransitions: closed.memoryPressureTransitions
      )
      hitchRateWindowStart = closed.hitchRateWindowStart
      hitchLinesInSecond = closed.hitchLinesInSecond
      tickSamples.reserveCapacity(400)
      return closed
    }
  }

  private struct WriterState: Sendable {
    var logURL: URL
    var handle: FileHandle?
    var bytesWritten: UInt64 = 0
  }

  public var logURL: URL {
    writerState.withLock { $0.logURL }
  }

  private let lock = OSAllocatedUnfairLock(initialState: WindowAccum())
  private let writerQueue = DispatchQueue(
    label: "top.jaxcn.jaxbuffer.perflog", qos: .utility, autoreleaseFrequency: .workItem
  )
  private let t0: CFTimeInterval = CACurrentMediaTime()
  private let traceFrames: Bool
  private let maxFileBytes: UInt64 = 2 * 1024 * 1024
  private let summaryIntervalSeconds: CFTimeInterval
  private let resourceRoot: URL?
  private let writerState: OSAllocatedUnfairLock<WriterState>

  private convenience init() {
    let isTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
      || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
      || NSClassFromString("XCTestCase") != nil
      || ProcessInfo.processInfo.processName.lowercased().contains("xctest")
    let url: URL
    if isTest {
      url = FileManager.default.temporaryDirectory
        .appendingPathComponent("jax_buffer_test_perf.log")
    } else {
      let logsDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/top.jaxcn.buffer", isDirectory: true)
      url = logsDir.appendingPathComponent("perf.log")
    }
    self.init(logURL: url)
  }

  // Isolated sinks let diagnostics and tests exercise the real writer without resetting shared.
  init(logURL: URL, resourceRoot: URL? = nil, summaryIntervalSeconds: CFTimeInterval = 5,
       traceFrames: Bool = CommandLine.arguments.contains("--trace-frame-stages")) {
    self.traceFrames = traceFrames
    self.resourceRoot = resourceRoot
    self.summaryIntervalSeconds = summaryIntervalSeconds
    self.writerState = OSAllocatedUnfairLock(initialState: WriterState(logURL: logURL))
    self.lock.withLock { $0.tickSamples.reserveCapacity(400) }
    emitSessionStart()
  }

  /// Resets in-memory counters and redirects output to a fresh file (used by deterministic tests).
  public func resetForTesting(logURL: URL? = nil) {
    lock.withLock {
      $0 = WindowAccum()
      $0.tickSamples.reserveCapacity(400)
    }
    writerQueue.sync {
      writerState.withLock { state in
        try? state.handle?.close()
        state = WriterState(logURL: logURL ?? state.logURL)
        try? FileManager.default.removeItem(at: state.logURL)
      }
    }
    emitSessionStart()
  }

  public func flushSynchronouslyForTesting() {
    writerQueue.sync {
      writerState.withLock { try? $0.handle?.synchronize() }
    }
  }

  public func snapshotStats() -> PerfSnapshot {
    let window = lock.withLock { $0 }
    return Self.makeSnapshot(from: window)
  }

  public func snapshotMainThreadCalls() -> MainThreadCalls {
    lock.withLock { $0.mainCalls }
  }

  public func recordFrameTick(
    totalMs: Double,
    advanceMs: Double,
    decodeMs: Double,
    gpuSyncMs: Double,
    silhouetteMs: Double,
    cursorMs: Double,
    intent: String,
    clip: String,
    frameIndex: Int,
    frameJump: Int,
    cadenceHz: Double
  ) {
    let now = CACurrentMediaTime()
    let (hitch, summary): (Bool, WindowAccum?) = lock.withLock { acc in
      acc.tickCount += 1
      acc.tickSumMs += totalMs
      if acc.tickSamples.count < 400 {
        acc.tickSamples.append(totalMs)
      }
      if totalMs > acc.maxTickMs { acc.maxTickMs = totalMs }
      if advanceMs > acc.maxAdvanceMs { acc.maxAdvanceMs = advanceMs }
      if decodeMs > acc.maxDecodeMs { acc.maxDecodeMs = decodeMs }
      if gpuSyncMs > acc.maxGPUSyncMs { acc.maxGPUSyncMs = gpuSyncMs }
      if silhouetteMs > acc.maxSilhouetteMs { acc.maxSilhouetteMs = silhouetteMs }
      if cursorMs > acc.maxCursorMs { acc.maxCursorMs = cursorMs }
      if totalMs >= 16.0 { acc.hitches16 += 1 }
      if totalMs >= 33.0 { acc.hitches33 += 1 }
      if totalMs >= 50.0 { acc.hitches50 += 1 }
      if frameJump > 1 { acc.droppedFrames += (frameJump - 1) }

      acc.lastIntent = intent
      acc.lastClip = clip
      acc.lastCadenceHz = cadenceHz

      let hitch = totalMs >= 16.0 && Self.allowHitchLine(&acc, now: now)
      let due = now - acc.windowStart >= summaryIntervalSeconds
      return (hitch, due ? acc.takeWindow(now: now) : nil)
    }

    if hitch {
      emitLine(tag: "HITCH.FRAME", detail: String(
        format: "total=%.2fms adv=%.2fms dec=%.2fms gpu=%.2fms sil=%.2fms cur=%.2fms hz=%.0f intent=%@ clip=%@ f=%d jump=%d",
        totalMs, advanceMs, decodeMs, gpuSyncMs, silhouetteMs, cursorMs, cadenceHz, intent, clip, frameIndex, frameJump
      ))
    }
    if let summary { emitSummary(summary, now: now) }
  }

  /// Supply the measured gap between presentations, never CPU work or a target cadence.
  public func recordDisplayInterval(ms: Double) {
    guard ms.isFinite, ms > 0 else { return }
    lock.withLock { acc in
      acc.displayIntervalCount += 1
      if ms >= 16.67 { acc.displayHitches16 += 1 }
      if ms >= 33.33 { acc.displayHitches33 += 1 }
      if ms >= 50.0 { acc.displayHitches50 += 1 }
    }
  }

  public func flushSummaryNow() {
    let now = CACurrentMediaTime()
    let summary: WindowAccum? = lock.withLock { acc in
      acc.hasSamples ? acc.takeWindow(now: now) : nil
    }
    if let summary { emitSummary(summary, now: now) }
  }

  private func emitSummary(_ window: WindowAccum, now: CFTimeInterval) {
    emitLine(tag: "SUMMARY", detail: Self.formatSummaryLine(acc: window, elapsedSec: now - window.windowStart))
  }

  public func recordWebPDecode(
    clip: String,
    frameIndex: Int,
    ms: Double,
    cacheHit: Bool,
    onMainThread: Bool,
    hasPatch: Bool
  ) {
    let now = CACurrentMediaTime()
    let hitch = lock.withLock { acc in
      if cacheHit {
        acc.decodeHits += 1
      } else {
        acc.decodeMisses += 1
        if onMainThread {
          acc.mainThreadDecodeMisses += 1
          acc.mainCalls.mainColdDecodeCalls += 1
        }
      }
      if ms > acc.maxDecodeMs { acc.maxDecodeMs = ms }
      return !cacheHit && onMainThread && ms >= 4.0 && Self.allowHitchLine(&acc, now: now)
    }
    if hitch {
      emitLine(tag: "HITCH.DECODE", detail: String(
        format: "ms=%.2f clip=%@ f=%d patch=%d onMain=1", ms, clip, frameIndex, hasPatch ? 1 : 0
      ))
    }
  }

  public func recordClipOpen(
    name: String,
    frames: Int,
    bytes: Int,
    fastRandomAccess: Bool,
    ms: Double,
    cacheHit: Bool,
    onMainThread: Bool
  ) {
    guard !cacheHit && (onMainThread || ms >= 8.0) else { return }
    emitLine(tag: (onMainThread && ms >= 6.0) ? "HITCH.CLIP_OPEN" : "CLIP.OPEN", detail: String(
      format: "ms=%.2f onMain=%d fast=%d frames=%d mb=%.2f clip=%@",
      ms, onMainThread ? 1 : 0, fastRandomAccess ? 1 : 0, frames, Double(bytes) / 1_000_000.0, name
    ))
  }

  public func recordTransitionHandoff(
    from: String,
    to: String,
    segmentCount: Int,
    firstClip: String,
    clipOpenMs: Double,
    firstFrameDecodeMs: Double,
    firstFrameCacheHit: Bool,
    gpuSyncMs: Double,
    totalMs: Double
  ) {
    lock.withLock { acc in
      acc.transitionCount += 1
      if totalMs > acc.maxTransitionMs { acc.maxTransitionMs = totalMs }
    }
    emitLine(tag: totalMs >= 10.0 ? "HITCH.TRANSITION" : "TRANSITION", detail: String(
      format: "%@ -> %@ segs=%d first=%@ open=%.2fms dec=%.2fms(hit=%d) gpu=%.2fms total=%.2fms",
      from, to, segmentCount, firstClip, clipOpenMs, firstFrameDecodeMs, firstFrameCacheHit ? 1 : 0, gpuSyncMs, totalMs
    ))
  }

  /// CPU time spent synchronizing the layers. This is not a presentation timestamp.
  public func recordTransitionGPUCommit(intent: String, generation: UInt64, gpuSyncMs: Double) {
    lock.withLock { acc in
      acc.transitionGPUCommits += 1
      acc.maxTransitionGPUSyncMs = max(acc.maxTransitionGPUSyncMs, gpuSyncMs)
    }
    emitLine(tag: "TRANSITION.GPU", detail: String(
      format: "intent=%@ generation=%llu gpuSyncMs=%.3f", intent, generation, gpuSyncMs
    ))
  }

  /// A stage can fire after the initial transition handoff, including on a later tick.
  public func recordMultiStageEntry(
    intent: String,
    stageIndex: Int,
    frameIndex: Int? = nil,
    foleyMs: Double,
    bubbleMs: Double,
    totalMs: Double? = nil
  ) {
    lock.withLock { acc in
      acc.multiStageEntries += 1
      acc.maxFoleyMs = max(acc.maxFoleyMs, foleyMs)
      acc.maxBubbleMs = max(acc.maxBubbleMs, bubbleMs)
    }
    emitLine(tag: "MULTISTAGE.ENTRY", detail: String(
      format: "intent=%@ stage=%d foleyMs=%.3f bubbleMs=%.3f", intent, stageIndex, foleyMs, bubbleMs
    ) + (frameIndex.map { " f=\($0)" } ?? "") + (totalMs.map { String(format: " totalMs=%.3f", $0) } ?? ""))
  }

  public func recordSegmentBoundary(
    fromClip: String,
    toClip: String,
    frameIndex: Int,
    decodeMs: Double,
    cacheHit: Bool,
    audioMs: Double,
    totalMs: Double
  ) {
    lock.withLock { acc in
      acc.segmentHandoffCount += 1
      if cacheHit { acc.segmentHandoffCacheHits += 1 }
    }
    emitLine(tag: (totalMs >= 8.0 || !cacheHit) ? "HITCH.SEAM" : "HANDOFF.SEAM", detail: String(
      format: "%@ -> %@ f=%d dec=%.2fms(hit=%d) audio=%.2fms total=%.2fms",
      fromClip, toClip, frameIndex, decodeMs, cacheHit ? 1 : 0, audioMs, totalMs
    ))
  }

  public func recordSilhouetteBuild(frameKey: String, ms: Double, dim: Int, cacheSize: Int) {
    recordSilhouetteBuild(
      frameKey: frameKey, ms: ms, dim: dim, cacheSize: cacheSize, onMainThread: Thread.isMainThread
    )
  }

  public func recordSilhouetteBuild(
    frameKey: String, ms: Double, dim: Int, cacheSize: Int, onMainThread: Bool, discarded: Bool = false
  ) {
    let now = CACurrentMediaTime()
    let hitch = lock.withLock { acc in
      if onMainThread {
        acc.mainThreadSilhouetteBuilds += 1
      } else {
        acc.backgroundSilhouetteBuilds += 1
      }
      if discarded { acc.silhouetteDiscards += 1 }
      if ms > acc.maxSilhouetteMs { acc.maxSilhouetteMs = ms }
      return ms >= 2.5 && Self.allowHitchLine(&acc, now: now)
    }
    if hitch {
      emitLine(tag: "HITCH.SILHOUETTE", detail: String(
        format: "ms=%.2f dim=%d cache=%d key=%@ onMain=%d discarded=%d",
        ms, dim, cacheSize, frameKey, onMainThread ? 1 : 0, discarded ? 1 : 0
      ))
    }
  }

  /// For results declared stale at publication, after the build has already been recorded.
  public func recordSilhouetteDiscard() {
    lock.withLock { $0.silhouetteDiscards += 1 }
  }

  public func recordCursorRectInvalidation(reason: String, bandCount: Int, ms: Double) {
    let now = CACurrentMediaTime()
    let hitch = lock.withLock { acc in
      acc.cursorInvalidations += 1
      if ms > acc.maxCursorMs { acc.maxCursorMs = ms }
      return ms >= 2.5 && Self.allowHitchLine(&acc, now: now)
    }
    if hitch {
      emitLine(tag: "HITCH.CURSOR", detail: String(format: "ms=%.2f bands=%d reason=%@", ms, bandCount, reason))
    }
  }

  public func recordWindowListIPC(caller: String, ms: Double, windowCount: Int, onMainThread: Bool) {
    let now = CACurrentMediaTime()
    let hitch = lock.withLock { acc in
      if onMainThread {
        acc.mainWindowListIPCs += 1
        acc.mainCalls.mainWindowIPCCalls += 1
        if ms > acc.maxMainWindowListIPCMs { acc.maxMainWindowListIPCMs = ms }
      } else {
        acc.bgWindowListIPCs += 1
        if ms > acc.maxBgWindowListIPCMs { acc.maxBgWindowListIPCMs = ms }
      }
      return ms >= (onMainThread ? 4.0 : 30.0) && Self.allowHitchLine(&acc, now: now)
    }
    if hitch {
      emitLine(tag: onMainThread ? "HITCH.IPC_MAIN" : "IPC.BG_SLOW", detail: String(
        format: "ms=%.2f onMain=%d wins=%d caller=%@", ms, onMainThread ? 1 : 0, windowCount, caller
      ))
    }
  }

  /// Pair with recordAudioDispatch at the hardware boundary, including failed attempts.
  /// The legacy synchronous recordAudioStart path already accounts for its own hardware call.
  public func recordAudioHardwareCall(onMainThread: Bool = Thread.isMainThread) {
    guard onMainThread else { return }
    lock.withLock { acc in
      acc.mainAudioHwCalls += 1
      acc.mainCalls.mainAudioHwCalls += 1
    }
  }

  public func recordAudioStart(file: String, cached: Bool, ms: Double, isDance: Bool) {
    // Legacy synchronous callers report the hardware start here, before any hitch filtering.
    recordAudioHardwareCall()
    if ms >= 4.0 || isDance {
      emitLine(tag: ms >= 4.0 ? "HITCH.AUDIO" : "AUDIO.START", detail: String(
        format: "ms=%.2f cached=%d dance=%d file=%@", ms, cached ? 1 : 0, isDance ? 1 : 0, file
      ))
    }
  }

  public func recordAudioDispatch(
    file: String, channel: String, isDance: Bool, mainDispatchMs: Double, backendPrepareMs: Double,
    cached: Bool, succeeded: Bool
  ) {
    lock.withLock { acc in
      acc.audioDispatches += 1
      acc.maxAudioMainDispatchMs = max(acc.maxAudioMainDispatchMs, mainDispatchMs)
      acc.maxAudioBackendPrepareMs = max(acc.maxAudioBackendPrepareMs, backendPrepareMs)
    }
    emitLine(tag: "AUDIO.DISPATCH", detail: String(
      format: "file=%@ channel=%@ dance=%d mainDispatchMs=%.3f backendPrepareMs=%.3f cached=%d succeeded=%d",
      file, channel, isDance ? 1 : 0, mainDispatchMs, backendPrepareMs, cached ? 1 : 0, succeeded ? 1 : 0
    ))
  }

  /// All six timestamps are seconds on the same monotonic clock (CACurrentMediaTime).
  public func recordAsyncStageTimestamps(
    kind: String, id: some CustomStringConvertible & Sendable,
    requestCreated: CFTimeInterval, queueEnqueued: CFTimeInterval, executionStarted: CFTimeInterval,
    completed: CFTimeInterval, mainReceived: CFTimeInterval, applied: CFTimeInterval
  ) {
    recordAsyncStageTimestamps(
      kind: kind, id: id, requestCreated: requestCreated, queueEnqueued: queueEnqueued,
      executionStarted: executionStarted, completed: completed, mainReceived: mainReceived,
      applied: applied, discarded: false
    )
  }

  /// For a stale request, 'applied' marks the time of the discard decision.
  public func recordAsyncStageTimestamps(
    kind: String, id: some CustomStringConvertible & Sendable,
    requestCreated: CFTimeInterval, queueEnqueued: CFTimeInterval, executionStarted: CFTimeInterval,
    completed: CFTimeInterval, mainReceived: CFTimeInterval, applied: CFTimeInterval, discarded: Bool,
    firstFrame: Bool = false
  ) {
    guard requestCreated.isFinite, applied.isFinite, requestCreated <= queueEnqueued,
          queueEnqueued <= executionStarted, executionStarted <= completed,
          completed <= mainReceived, mainReceived <= applied else {
      emitLine(tag: "ASYNC.INVALID", detail: "kind=\(kind) id=\(id)")
      return
    }
    let queueWaitMs = (executionStarted - queueEnqueued) * 1000
    let isSlowOrDiscarded = discarded || applied >= requestCreated + 0.016 || executionStarted >= queueEnqueued + 0.008
    let shouldEmitDetail: Bool = lock.withLock { acc in
      acc.asyncStageCount += 1
      acc.maxQueueWaitMs = max(acc.maxQueueWaitMs, queueWaitMs)
      if kind == "frame" {
        return firstFrame || traceFrames || isSlowOrDiscarded
      }
      if kind == "activeExternalWindow" && !traceFrames && !isSlowOrDiscarded {
        if acc.loggedPassiveWindowStageInWindow { return false }
        acc.loggedPassiveWindowStageInWindow = true
      }
      return true
    }
    guard shouldEmitDetail else { return }
    emitLine(tag: "ASYNC.STAGES", detail: String(
      format: "kind=%@ id=%@ requestCreated=%.6f queueEnqueued=%.6f executionStarted=%.6f completed=%.6f mainReceived=%.6f applied=%.6f discarded=%d enqueueMs=%.3f queueWaitMs=%.3f executionMs=%.3f mainWaitMs=%.3f applyMs=%.3f totalMs=%.3f",
      kind, id.description, requestCreated, queueEnqueued, executionStarted, completed, mainReceived,
      applied, discarded ? 1 : 0, (queueEnqueued - requestCreated) * 1000, queueWaitMs,
      (completed - executionStarted) * 1000, (mainReceived - completed) * 1000,
      (applied - mainReceived) * 1000, (applied - requestCreated) * 1000
    ))
  }

  public func recordMouseEvent(earlyOut: Bool) {
    lock.withLock { acc in
      acc.mouseEventsTotal += 1
      if earlyOut { acc.mouseEventsEarlyOut += 1 }
    }
  }

  public func recordMainThreadTask(kind: String, ms: Double, detail: String = "") {
    guard ms >= 6.0 else { return }
    let now = CACurrentMediaTime()
    let allowed = lock.withLock { Self.allowHitchLine(&$0, now: now) }
    guard allowed else { return }
    emitLine(tag: "HITCH.MAIN", detail: String(
      format: "ms=%.2f kind=%@%@", ms, kind, detail.isEmpty ? "" : " \(detail)"
    ))
  }

  public func recordMenuAction(
    kind: String,
    target: String,
    ms: Double,
    waitMs: Double = 0,
    detail: String = ""
  ) {
    let isHitch = ms >= 8.0
    lock.withLock { acc in
      acc.menuSwitchCount += 1
      if ms > acc.maxMenuSwitchMs { acc.maxMenuSwitchMs = ms }
      if isHitch { acc.menuHitches += 1 }
    }
    emitLine(tag: isHitch ? "HITCH.MENU" : "MENU.\(kind)", detail: String(
      format: "kind=%@ target=%@ ms=%.2f wait=%.0fms%@",
      kind, target, ms, waitMs, detail.isEmpty ? "" : " \(detail)"
    ))
  }

  public func recordCacheEvent(
    displayHit: Int = 0,
    displayJoin: Int = 0,
    displayColdMiss: Int = 0,
    displayRejected: Int = 0,
    prefetchDecode: Int = 0,
    prefetchPromoted: Int = 0,
    prefetchRejected: Int = 0,
    prefetchCancelled: Int = 0
  ) {
    lock.withLock { acc in
      acc.displayCacheHits += displayHit
      acc.displayJoinedInflight += displayJoin
      acc.displayColdMisses += displayColdMiss
      acc.displayRejected += displayRejected
      acc.prefetchDecodes += prefetchDecode
      acc.prefetchPromoted += prefetchPromoted
      acc.prefetchRejected += prefetchRejected
      acc.prefetchCancelled += prefetchCancelled
    }
  }

  public func recordCommittedFrame(skipped: Int = 0) {
    lock.withLock { acc in
      acc.committedFrames += 1
      if skipped > 0 { acc.committedFrameSkips += skipped }
    }
  }

  private static func pressureSeverity(_ label: String) -> Int {
    switch label {
    case "critical": return 2
    case "warning": return 1
    default: return 0
    }
  }

  private static func pressureLabel(_ severity: Int) -> String {
    switch severity {
    case 2: return "critical"
    case 1: return "warning"
    default: return "normal"
    }
  }

  public func unregisterMemoryPressureCache(id: UUID) {
    lock.withLock { acc in
      guard acc.cachePressures.removeValue(forKey: id) != nil else { return }
      let aggregate = Self.pressureLabel(acc.cachePressures.values.max() ?? 0)
      if acc.memoryPressure != aggregate {
        acc.memoryPressure = aggregate
        acc.memoryPressureTransitions += 1
      }
    }
  }

  public func recordMemoryPressure(
    cacheId: UUID? = nil,
    cacheLabel: String = "stage",
    from previous: String,
    to current: String,
    evictedCount: Int,
    cancelledJobs: Int = 0,
    bytesBefore: Int,
    bytesAfter: Int,
    reservedBefore: Int = 0,
    reservedAfter: Int = 0,
    heldBytes: Int = 0,
    effectiveBudget: Int,
    lookaheadCap: Int?
  ) {
    let aggregateChanged: Bool = lock.withLock { acc in
      let nextAggregate: String
      if let cacheId {
        acc.cachePressures[cacheId] = Self.pressureSeverity(current)
        nextAggregate = Self.pressureLabel(acc.cachePressures.values.max() ?? 0)
      } else {
        nextAggregate = current
      }
      let changed = (acc.memoryPressure != nextAggregate)
      acc.memoryPressure = nextAggregate
      if changed { acc.memoryPressureTransitions += 1 }
      return changed
    }
    let workDone = evictedCount > 0 || cancelledJobs > 0 || bytesBefore != bytesAfter || reservedBefore != reservedAfter
    guard aggregateChanged || workDone else { return }
    let mb = 1024.0 * 1024.0
    let capText = lookaheadCap.map(String.init) ?? "unbounded"
    emitLine(tag: "CACHE.PRESSURE", detail: String(
      format: "cache=%@ %@ -> %@ evicted=%d cancelled=%d bytes=%.2fMB->%.2fMB reserved=%.2fMB->%.2fMB held=%.2fMB budget=%.2fMB lookaheadCap=%@",
      cacheLabel, previous, current, evictedCount, cancelledJobs,
      Double(bytesBefore) / mb, Double(bytesAfter) / mb,
      Double(reservedBefore) / mb, Double(reservedAfter) / mb,
      Double(heldBytes) / mb, Double(effectiveBudget) / mb, capText
    ))
  }

  // MARK: - Session identity

  private func emitSessionStart() {
    // A variable-refresh mode can report zero. Only read AppKit on the main thread,
    // and never synchronously hop to it from a decoder, an audio worker or the writer.
    let maximumHz: Int? = Thread.isMainThread
      ? MainActor.assumeIsolated { NSScreen.screens.first?.maximumFramesPerSecond } : nil
    let root = resourceRoot
    emitLine(tag: "SESSION.START", detail: Self.sessionDetails(resourceRoot: root, maximumHz: maximumHz))
  }

  private static func sessionDetails(resourceRoot: URL?, maximumHz: Int?) -> String {
    #if DEBUG
    let mode = "debug"
    #else
    let mode = "release"
    #endif
    let rss = String(format: "%.1f", currentResidentMemoryMB())
    let hardware = hardwareDetails(
      modeHz: CGDisplayCopyDisplayMode(CGMainDisplayID())?.refreshRate,
      maximumHz: maximumHz,
      audioOutput: defaultOutputDeviceName()
    )
    let fingerprint: String
    if let resourceRoot {
      fingerprint = (try? resourceFingerprint(at: resourceRoot)) ?? "unavailable"
    } else {
      fingerprint = bundledFingerprint
    }
    return "pid=\(ProcessInfo.processInfo.processIdentifier) rssMB=\(rss) build=\(mode)"
      + " resourceFingerprint=\(fingerprint) \(hardware)"
      + " args=\(CommandLine.arguments.dropFirst().joined(separator: " "))"
  }

  static func hardwareDetails(modeHz: Double?, maximumHz: Int?, audioOutput: String?) -> String {
    let refresh: String
    if let hz = modeHz, hz.isFinite && hz > 0 {
      refresh = String(format: "%.3f refreshSource=mode", hz)
    } else if let maximumHz, maximumHz > 0 {
      refresh = "\(maximumHz) refreshSource=maximum"
    } else {
      refresh = "unavailable refreshSource=unavailable"
    }
    let output = audioOutput.flatMap { $0.isEmpty ? nil : $0 } ?? "unavailable"
    return "refreshHz=\(refresh) audioOutput=\(output.debugDescription)"
  }

  // Packaged resources are immutable for this process. Redirecting the log must not
  // read the entire asset bundle again while a new measurement is underway.
  private static let bundledFingerprint = (AssetRootLocator.shared?.root).flatMap {
    try? resourceFingerprint(at: $0)
  } ?? "unavailable"

  /// SHA256 over ordered (relative UTF-8 path, NUL, 32-byte content digest) records.
  /// Paths, unlike timestamps or absolute install locations, identify renamed assets.
  static func resourceFingerprint(at root: URL) throws -> String {
    let paths = try FileManager.default.subpathsOfDirectory(atPath: root.path)
    var tree = SHA256()
    for path in paths.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
      let url = root.appendingPathComponent(path)
      let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
      let file = try FileHandle(forReadingFrom: url)
      defer { try? file.close() }
      var digest = SHA256()
      while true {
        let didRead = try autoreleasepool { () throws -> Bool in
          guard let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty else { return false }
          digest.update(data: chunk)
          return true
        }
        if !didRead { break }
      }
      tree.update(data: Data(path.utf8))
      tree.update(data: Data([0]))
      tree.update(data: Data(digest.finalize()))
    }
    return tree.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private static func defaultOutputDeviceName() -> String? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var device = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout.size(ofValue: device))
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
          device != kAudioObjectUnknown else { return nil }
    address.mSelector = kAudioObjectPropertyName
    var name: Unmanaged<CFString>?
    size = UInt32(MemoryLayout.size(ofValue: name))
    let status = withUnsafeMutablePointer(to: &name) {
      AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
    }
    guard status == noErr, let name else { return nil }
    return name.takeRetainedValue() as String
  }

  // MARK: - Helpers

  private static func allowHitchLine(_ acc: inout WindowAccum, now: CFTimeInterval) -> Bool {
    if now - acc.hitchRateWindowStart >= 1.0 {
      acc.hitchRateWindowStart = now
      acc.hitchLinesInSecond = 0
    }
    guard acc.hitchLinesInSecond < 25 else { return false }
    acc.hitchLinesInSecond += 1
    return true
  }

  private static func percentile95(_ samples: [Double]) -> Double {
    guard !samples.isEmpty else { return 0 }
    let sorted = samples.sorted()
    let idx = min(sorted.count - 1, max(0, Int(ceil(Double(sorted.count) * 0.95)) - 1))
    return sorted[idx]
  }

  private static func makeSnapshot(from acc: WindowAccum) -> PerfSnapshot {
    let avg = acc.tickCount > 0 ? (acc.tickSumMs / Double(acc.tickCount)) : 0
    return PerfSnapshot(
      mainCalls: acc.mainCalls,
      tickCount: acc.tickCount,
      avgTickMs: avg,
      p95TickMs: percentile95(acc.tickSamples),
      maxTickMs: acc.maxTickMs,
      hitches16Ms: acc.hitches16,
      hitches33Ms: acc.hitches33,
      hitches50Ms: acc.hitches50,
      displayIntervalCount: acc.displayIntervalCount,
      displayHitches16Ms: acc.displayHitches16,
      displayHitches33Ms: acc.displayHitches33,
      displayHitches50Ms: acc.displayHitches50,
      droppedFrames: acc.droppedFrames,
      decodeHits: acc.decodeHits,
      decodeMisses: acc.decodeMisses,
      mainThreadDecodeMisses: acc.mainThreadDecodeMisses,
      maxDecodeMs: acc.maxDecodeMs,
      displayCacheHits: acc.displayCacheHits,
      displayJoinedInflight: acc.displayJoinedInflight,
      displayColdMisses: acc.displayColdMisses,
      displayRejected: acc.displayRejected,
      prefetchDecodes: acc.prefetchDecodes,
      prefetchPromoted: acc.prefetchPromoted,
      prefetchRejected: acc.prefetchRejected,
      prefetchCancelled: acc.prefetchCancelled,
      committedFrames: acc.committedFrames,
      committedFrameSkips: acc.committedFrameSkips,
      silhouetteBuilds: acc.silhouetteBuilds,
      mainThreadSilhouetteBuilds: acc.mainThreadSilhouetteBuilds,
      backgroundSilhouetteBuilds: acc.backgroundSilhouetteBuilds,
      silhouetteDiscards: acc.silhouetteDiscards,
      maxSilhouetteMs: acc.maxSilhouetteMs,
      cursorInvalidations: acc.cursorInvalidations,
      maxCursorMs: acc.maxCursorMs,
      mainThreadWindowListIPCs: acc.mainWindowListIPCs,
      maxMainWindowListIPCMs: acc.maxMainWindowListIPCMs,
      backgroundWindowListIPCs: acc.bgWindowListIPCs,
      maxBackgroundWindowListIPCMs: acc.maxBgWindowListIPCMs,
      transitionCount: acc.transitionCount,
      maxTransitionMs: acc.maxTransitionMs,
      transitionGPUCommits: acc.transitionGPUCommits,
      maxTransitionGPUSyncMs: acc.maxTransitionGPUSyncMs,
      multiStageEntries: acc.multiStageEntries,
      maxFoleyMs: acc.maxFoleyMs,
      maxBubbleMs: acc.maxBubbleMs,
      audioDispatches: acc.audioDispatches,
      maxAudioMainDispatchMs: acc.maxAudioMainDispatchMs,
      maxAudioBackendPrepareMs: acc.maxAudioBackendPrepareMs,
      asyncStageCount: acc.asyncStageCount,
      maxQueueWaitMs: acc.maxQueueWaitMs,
      segmentHandoffCount: acc.segmentHandoffCount,
      segmentHandoffCacheHits: acc.segmentHandoffCacheHits,
      mouseEventsTotal: acc.mouseEventsTotal,
      mouseEventsEarlyOut: acc.mouseEventsEarlyOut,
      menuSwitchCount: acc.menuSwitchCount,
      maxMenuSwitchMs: acc.maxMenuSwitchMs,
      menuHitches: acc.menuHitches,
      memoryPressure: acc.memoryPressure,
      memoryPressureTransitions: acc.memoryPressureTransitions
    )
  }

  private static func formatSummaryLine(acc: WindowAccum, elapsedSec: CFTimeInterval) -> String {
    let fps = Double(acc.tickCount) / max(0.05, elapsedSec)
    let avg = acc.tickCount > 0 ? (acc.tickSumMs / Double(acc.tickCount)) : 0
    let p95 = percentile95(acc.tickSamples)
    let mousePerSec = Double(acc.mouseEventsTotal) / max(0.05, elapsedSec)
    let rss = currentResidentMemoryMB()
    let base = String(
      format: "fps=%.1f/%.0f intent=%@ clip=%@ tick(avg=%.2f p95=%.2f max=%.2f) gpuMax=%.2f dec(max=%.2f hit=%d miss=%d mainMiss=%d) sil(n=%d max=%.2f) cur(n=%d max=%.2f) ipc(main=%d/%.1f bg=%d/%.1f) tr(n=%d max=%.1f seam=%d/%d) menu(n=%d max=%.1f h=%d) mouse=%.0f/s(skip=%d) hitch(16=%d 33=%d 50=%d) drop=%d rss=%.1fMB",
      fps, acc.lastCadenceHz, acc.lastIntent, acc.lastClip,
      avg, p95, acc.maxTickMs, acc.maxGPUSyncMs,
      acc.maxDecodeMs, acc.decodeHits, acc.decodeMisses, acc.mainThreadDecodeMisses,
      acc.silhouetteBuilds, acc.maxSilhouetteMs,
      acc.cursorInvalidations, acc.maxCursorMs,
      acc.mainWindowListIPCs, acc.maxMainWindowListIPCMs,
      acc.bgWindowListIPCs, acc.maxBgWindowListIPCMs,
      acc.transitionCount, acc.maxTransitionMs, acc.segmentHandoffCacheHits, acc.segmentHandoffCount,
      acc.menuSwitchCount, acc.maxMenuSwitchMs, acc.menuHitches,
      mousePerSec, acc.mouseEventsEarlyOut,
      acc.hitches16, acc.hitches33, acc.hitches50, acc.droppedFrames, rss
    )
    let calls = acc.mainCalls
    return base
      + " mainAudioHwCalls=\(calls.mainAudioHwCalls) mainColdDecodeCalls=\(calls.mainColdDecodeCalls) mainWindowIPCCalls=\(calls.mainWindowIPCCalls)"
      + " display(n=\(acc.displayIntervalCount) 16.67=\(acc.displayHitches16) 33.33=\(acc.displayHitches33) 50=\(acc.displayHitches50))"
      + " silhouette(main=\(acc.mainThreadSilhouetteBuilds) bg=\(acc.backgroundSilhouetteBuilds) discarded=\(acc.silhouetteDiscards))"
      + String(
        format: " audio(n=%d mainHw=%d dispatchMax=%.3f prepareMax=%.3f) async(n=%d queueWaitMax=%.3f) transitionGPU(n=%d max=%.3f) entry(n=%d foleyMax=%.3f bubbleMax=%.3f) cache(dispHit=%d join=%d cold=%d dispRej=%d pre=%d promo=%d rej=%d can=%d) commit(n=%d skip=%d)",
        acc.audioDispatches, acc.mainAudioHwCalls, acc.maxAudioMainDispatchMs, acc.maxAudioBackendPrepareMs,
        acc.asyncStageCount, acc.maxQueueWaitMs, acc.transitionGPUCommits, acc.maxTransitionGPUSyncMs,
        acc.multiStageEntries, acc.maxFoleyMs, acc.maxBubbleMs,
        acc.displayCacheHits, acc.displayJoinedInflight, acc.displayColdMisses, acc.displayRejected,
        acc.prefetchDecodes, acc.prefetchPromoted, acc.prefetchRejected, acc.prefetchCancelled,
        acc.committedFrames, acc.committedFrameSkips
      )
      + " pressure=\(acc.memoryPressure)(tr=\(acc.memoryPressureTransitions))"
  }

  private static func currentResidentMemoryMB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
    let kr: kern_return_t = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
      }
    }
    guard kr == KERN_SUCCESS else { return 0 }
    return Double(info.resident_size) / (1024.0 * 1024.0)
  }

  /// Capture event time on the producer. Evaluate details (including SUMMARY and SESSION.START)
  /// on the serial writer, outside both the metrics and file-state critical sections.
  private func emitLine(tag: String, detail: @autoclosure @escaping @Sendable () -> String) {
    let relMs = (CACurrentMediaTime() - t0) * 1000.0
    let wallEpoch = Date().timeIntervalSince1970
    writerQueue.async {
      self.appendLineOnWriterQueue(wallEpoch: wallEpoch, relMs: relMs, tag: tag, detail: detail())
    }
  }

  private func appendLineOnWriterQueue(wallEpoch: TimeInterval, relMs: Double, tag: String, detail: String) {
    let sec = Int(wallEpoch)
    let msPart = Int((wallEpoch - Double(sec)) * 1000.0)
    var tmVal = tm()
    var t = time_t(sec)
    localtime_r(&t, &tmVal)
    let ts = String(
      format: "%02d:%02d:%02d.%03d",
      tmVal.tm_hour, tmVal.tm_min, tmVal.tm_sec, max(0, min(999, msPart))
    )
    let line = tag.withCString { String(format: "%@ [%9.1fms] %-16s %@\n", ts, relMs, $0, detail) }
    guard let data = line.data(using: .utf8) else { return }

    writerState.withLock { state in
      if state.handle == nil {
        openHandleOnWriterQueue(&state)
      }
      if state.bytesWritten + UInt64(data.count) > maxFileBytes {
        rotateOnWriterQueue(&state)
      }
      if let handle = state.handle {
        do {
          try handle.write(contentsOf: data)
          state.bytesWritten += UInt64(data.count)
        } catch {
          try? handle.close()
          state.handle = nil
        }
      }
    }
  }

  private func openHandleOnWriterQueue(_ writerState: inout WriterState) {
    let url = writerState.logURL
    let fm = FileManager.default
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !fm.fileExists(atPath: url.path) {
      fm.createFile(atPath: url.path, contents: nil)
    }
    if let attrs = try? fm.attributesOfItem(atPath: url.path),
       let sz = attrs[.size] as? UInt64 {
      writerState.bytesWritten = sz
    } else {
      writerState.bytesWritten = 0
    }
    if let handle = try? FileHandle(forWritingTo: url) {
      _ = try? handle.seekToEnd()
      writerState.handle = handle
    }
  }

  private func rotateOnWriterQueue(_ writerState: inout WriterState) {
    try? writerState.handle?.close()
    writerState.handle = nil
    let url = writerState.logURL
    let backup = url.appendingPathExtension("1")
    let fm = FileManager.default
    try? fm.removeItem(at: backup)
    try? fm.moveItem(at: url, to: backup)
    fm.createFile(atPath: url.path, contents: nil)
    writerState.bytesWritten = 0
    openHandleOnWriterQueue(&writerState)
  }
}
