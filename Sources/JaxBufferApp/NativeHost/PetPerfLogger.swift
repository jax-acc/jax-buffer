import Darwin
import Foundation
import os
import QuartzCore

/// Zero-blocking structured performance & hitch telemetry logger for Jax Buffer.
///
/// - Accumulates per-frame, transition-handoff, WebP decode, silhouette, cursor-rect, audio,
///   and WindowServer IPC timings using an `OSAllocatedUnfairLock` (nanosecond overhead, zero
///   per-frame heap strings on the hot path).
/// - Emits a compact 5-second health summary plus immediate hitch/transition lines to
///   `~/Library/Logs/top.jaxcn.buffer/perf.log` on a dedicated `.utility` serial queue with a
///   persistent file handle and 2 MB log rotation (never blocks `@MainActor`).
public final class PetPerfLogger: @unchecked Sendable {
  public static let shared = PetPerfLogger()

  public struct PerfSnapshot: Sendable, Equatable {
    public let tickCount: Int
    public let avgTickMs: Double
    public let p95TickMs: Double
    public let maxTickMs: Double
    public let hitches16Ms: Int
    public let hitches33Ms: Int
    public let hitches50Ms: Int
    public let droppedFrames: Int
    public let decodeHits: Int
    public let decodeMisses: Int
    public let mainThreadDecodeMisses: Int
    public let maxDecodeMs: Double
    public let silhouetteBuilds: Int
    public let maxSilhouetteMs: Double
    public let cursorInvalidations: Int
    public let maxCursorMs: Double
    public let mainThreadWindowListIPCs: Int
    public let maxMainWindowListIPCMs: Double
    public let backgroundWindowListIPCs: Int
    public let maxBackgroundWindowListIPCMs: Double
    public let transitionCount: Int
    public let maxTransitionMs: Double
    public let segmentHandoffCount: Int
    public let segmentHandoffCacheHits: Int
    public let mouseEventsTotal: Int
    public let mouseEventsEarlyOut: Int
    public let menuSwitchCount: Int
    public let maxMenuSwitchMs: Double
    public let menuHitches: Int
  }

  private struct WindowAccum {
    var windowStart: CFTimeInterval = CACurrentMediaTime()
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
    var droppedFrames: Int = 0

    var decodeHits: Int = 0
    var decodeMisses: Int = 0
    var mainThreadDecodeMisses: Int = 0
    var silhouetteBuilds: Int = 0
    var cursorInvalidations: Int = 0

    var mainWindowListIPCs: Int = 0
    var maxMainWindowListIPCMs: Double = 0
    var bgWindowListIPCs: Int = 0
    var maxBgWindowListIPCMs: Double = 0

    var transitionCount: Int = 0
    var maxTransitionMs: Double = 0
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

    mutating func resetWindow(now: CFTimeInterval) {
      windowStart = now
      tickCount = 0
      tickSumMs = 0
      tickSamples.removeAll(keepingCapacity: true)
      maxTickMs = 0
      maxAdvanceMs = 0
      maxDecodeMs = 0
      maxGPUSyncMs = 0
      maxSilhouetteMs = 0
      maxCursorMs = 0
      hitches16 = 0
      hitches33 = 0
      hitches50 = 0
      droppedFrames = 0
      decodeHits = 0
      decodeMisses = 0
      mainThreadDecodeMisses = 0
      silhouetteBuilds = 0
      cursorInvalidations = 0
      mainWindowListIPCs = 0
      maxMainWindowListIPCMs = 0
      bgWindowListIPCs = 0
      maxBgWindowListIPCMs = 0
      transitionCount = 0
      maxTransitionMs = 0
      segmentHandoffCount = 0
      segmentHandoffCacheHits = 0
      mouseEventsTotal = 0
      mouseEventsEarlyOut = 0
      menuSwitchCount = 0
      maxMenuSwitchMs = 0
      menuHitches = 0
    }
  }

  private struct WriterState {
    var logURL: URL
    var handle: FileHandle?
    var bytesWritten: UInt64 = 0
  }

  public var logURL: URL {
    writerQueue.sync { writerState.logURL }
  }

  private let lock = OSAllocatedUnfairLock(initialState: WindowAccum())
  private let writerQueue = DispatchQueue(label: "top.jaxcn.jaxbuffer.perflog", qos: .utility)
  private let t0: CFTimeInterval = CACurrentMediaTime()
  private let maxFileBytes: UInt64 = 2 * 1024 * 1024
  private let summaryIntervalSeconds: CFTimeInterval = 5.0
  private var writerState: WriterState

  private init() {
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
      try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
      url = logsDir.appendingPathComponent("perf.log")
    }
    self.writerState = WriterState(logURL: url, handle: nil, bytesWritten: 0)
    self.lock.withLock { $0.tickSamples.reserveCapacity(400) }
    emitLine(
      tag: "SESSION.START",
      detail: "pid=\(ProcessInfo.processInfo.processIdentifier) rssMB=\(String(format: "%.1f", Self.currentResidentMemoryMB())) args=\(CommandLine.arguments.dropFirst().joined(separator: " "))"
    )
  }

  /// Resets in-memory counters and redirects output to a fresh file (used by deterministic tests).
  public func resetForTesting(logURL: URL? = nil) {
    let now = CACurrentMediaTime()
    lock.withLock { $0.resetWindow(now: now) }
    writerQueue.sync {
      try? writerState.handle?.close()
      writerState.handle = nil
      if let logURL {
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        writerState.logURL = logURL
      }
      try? FileManager.default.removeItem(at: writerState.logURL)
      writerState.bytesWritten = 0
    }
  }

  public func flushSynchronouslyForTesting() {
    writerQueue.sync {
      try? writerState.handle?.synchronize()
    }
  }

  public func snapshotStats() -> PerfSnapshot {
    lock.withLock { Self.makeSnapshot(from: $0) }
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
    let (hitchLine, summaryLine): (String?, String?) = lock.withLock { acc in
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

      var hitchOut: String? = nil
      if totalMs >= 16.0 && Self.allowHitchLine(&acc, now: now) {
        hitchOut = String(
          format: "total=%.2fms adv=%.2fms dec=%.2fms gpu=%.2fms sil=%.2fms cur=%.2fms hz=%.0f intent=%@ clip=%@ f=%d jump=%d",
          totalMs, advanceMs, decodeMs, gpuSyncMs, silhouetteMs, cursorMs, cadenceHz, intent, clip, frameIndex, frameJump
        )
      }

      var summaryOut: String? = nil
      let elapsed = now - acc.windowStart
      if elapsed >= summaryIntervalSeconds && acc.tickCount > 0 {
        summaryOut = Self.formatSummaryLine(acc: acc, elapsedSec: elapsed)
        acc.resetWindow(now: now)
      }
      return (hitchOut, summaryOut)
    }

    if let hitchLine {
      emitLine(tag: "HITCH.FRAME", detail: hitchLine)
    }
    if let summaryLine {
      emitLine(tag: "SUMMARY", detail: summaryLine)
    }
  }

  public func flushSummaryNow() {
    let now = CACurrentMediaTime()
    let summaryLine: String? = lock.withLock { acc in
      let elapsed = max(0.05, now - acc.windowStart)
      guard acc.tickCount > 0 || acc.transitionCount > 0 || acc.mainWindowListIPCs > 0 || acc.bgWindowListIPCs > 0 || acc.menuSwitchCount > 0 else {
        return nil
      }
      let line = Self.formatSummaryLine(acc: acc, elapsedSec: elapsed)
      acc.resetWindow(now: now)
      return line
    }
    if let summaryLine {
      emitLine(tag: "SUMMARY", detail: summaryLine)
    }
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
    let hitch: String? = lock.withLock { acc in
      if cacheHit {
        acc.decodeHits += 1
      } else {
        acc.decodeMisses += 1
        if onMainThread {
          acc.mainThreadDecodeMisses += 1
        }
      }
      if ms > acc.maxDecodeMs { acc.maxDecodeMs = ms }
      if !cacheHit && onMainThread && ms >= 4.0 && Self.allowHitchLine(&acc, now: now) {
        return String(
          format: "ms=%.2f clip=%@ f=%d patch=%d onMain=1",
          ms, clip, frameIndex, hasPatch ? 1 : 0
        )
      }
      return nil
    }
    if let hitch {
      emitLine(tag: "HITCH.DECODE", detail: hitch)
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
    let detail = String(
      format: "ms=%.2f onMain=%d fast=%d frames=%d mb=%.2f clip=%@",
      ms, onMainThread ? 1 : 0, fastRandomAccess ? 1 : 0, frames, Double(bytes) / 1_000_000.0, name
    )
    emitLine(tag: (onMainThread && ms >= 6.0) ? "HITCH.CLIP_OPEN" : "CLIP.OPEN", detail: detail)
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
    let detail = String(
      format: "%@ -> %@ segs=%d first=%@ open=%.2fms dec=%.2fms(hit=%d) gpu=%.2fms total=%.2fms",
      from, to, segmentCount, firstClip, clipOpenMs, firstFrameDecodeMs, firstFrameCacheHit ? 1 : 0, gpuSyncMs, totalMs
    )
    emitLine(tag: totalMs >= 10.0 ? "HITCH.TRANSITION" : "TRANSITION", detail: detail)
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
    let detail = String(
      format: "%@ -> %@ f=%d dec=%.2fms(hit=%d) audio=%.2fms total=%.2fms",
      fromClip, toClip, frameIndex, decodeMs, cacheHit ? 1 : 0, audioMs, totalMs
    )
    emitLine(tag: (totalMs >= 8.0 || !cacheHit) ? "HITCH.SEAM" : "HANDOFF.SEAM", detail: detail)
  }

  public func recordSilhouetteBuild(frameKey: String, ms: Double, dim: Int, cacheSize: Int) {
    let now = CACurrentMediaTime()
    let hitch: String? = lock.withLock { acc in
      acc.silhouetteBuilds += 1
      if ms > acc.maxSilhouetteMs { acc.maxSilhouetteMs = ms }
      if ms >= 2.5 && Self.allowHitchLine(&acc, now: now) {
        return String(format: "ms=%.2f dim=%d cache=%d key=%@", ms, dim, cacheSize, frameKey)
      }
      return nil
    }
    if let hitch {
      emitLine(tag: "HITCH.SILHOUETTE", detail: hitch)
    }
  }

  public func recordCursorRectInvalidation(reason: String, bandCount: Int, ms: Double) {
    let now = CACurrentMediaTime()
    let hitch: String? = lock.withLock { acc in
      acc.cursorInvalidations += 1
      if ms > acc.maxCursorMs { acc.maxCursorMs = ms }
      if ms >= 2.5 && Self.allowHitchLine(&acc, now: now) {
        return String(format: "ms=%.2f bands=%d reason=%@", ms, bandCount, reason)
      }
      return nil
    }
    if let hitch {
      emitLine(tag: "HITCH.CURSOR", detail: hitch)
    }
  }

  public func recordWindowListIPC(caller: String, ms: Double, windowCount: Int, onMainThread: Bool) {
    let now = CACurrentMediaTime()
    let hitch: String? = lock.withLock { acc in
      if onMainThread {
        acc.mainWindowListIPCs += 1
        if ms > acc.maxMainWindowListIPCMs { acc.maxMainWindowListIPCMs = ms }
      } else {
        acc.bgWindowListIPCs += 1
        if ms > acc.maxBgWindowListIPCMs { acc.maxBgWindowListIPCMs = ms }
      }
      if ((onMainThread && ms >= 4.0) || (!onMainThread && ms >= 30.0)) && Self.allowHitchLine(&acc, now: now) {
        return String(format: "ms=%.2f onMain=%d wins=%d caller=%@", ms, onMainThread ? 1 : 0, windowCount, caller)
      }
      return nil
    }
    if let hitch {
      emitLine(tag: onMainThread ? "HITCH.IPC_MAIN" : "IPC.BG_SLOW", detail: hitch)
    }
  }

  public func recordAudioStart(file: String, cached: Bool, ms: Double, isDance: Bool) {
    if ms >= 4.0 || isDance {
      let detail = String(format: "ms=%.2f cached=%d dance=%d file=%@", ms, cached ? 1 : 0, isDance ? 1 : 0, file)
      emitLine(tag: ms >= 4.0 ? "HITCH.AUDIO" : "AUDIO.START", detail: detail)
    }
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
    let suffix = detail.isEmpty ? "" : " \(detail)"
    emitLine(tag: "HITCH.MAIN", detail: String(format: "ms=%.2f kind=%@%@", ms, kind, suffix))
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
    let suffix = detail.isEmpty ? "" : " \(detail)"
    let line = String(
      format: "kind=%@ target=%@ ms=%.2f wait=%.0fms%@",
      kind, target, ms, waitMs, suffix
    )
    emitLine(tag: isHitch ? "HITCH.MENU" : "MENU.\(kind)", detail: line)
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
      tickCount: acc.tickCount,
      avgTickMs: avg,
      p95TickMs: percentile95(acc.tickSamples),
      maxTickMs: acc.maxTickMs,
      hitches16Ms: acc.hitches16,
      hitches33Ms: acc.hitches33,
      hitches50Ms: acc.hitches50,
      droppedFrames: acc.droppedFrames,
      decodeHits: acc.decodeHits,
      decodeMisses: acc.decodeMisses,
      mainThreadDecodeMisses: acc.mainThreadDecodeMisses,
      maxDecodeMs: acc.maxDecodeMs,
      silhouetteBuilds: acc.silhouetteBuilds,
      maxSilhouetteMs: acc.maxSilhouetteMs,
      cursorInvalidations: acc.cursorInvalidations,
      maxCursorMs: acc.maxCursorMs,
      mainThreadWindowListIPCs: acc.mainWindowListIPCs,
      maxMainWindowListIPCMs: acc.maxMainWindowListIPCMs,
      backgroundWindowListIPCs: acc.bgWindowListIPCs,
      maxBackgroundWindowListIPCMs: acc.maxBgWindowListIPCMs,
      transitionCount: acc.transitionCount,
      maxTransitionMs: acc.maxTransitionMs,
      segmentHandoffCount: acc.segmentHandoffCount,
      segmentHandoffCacheHits: acc.segmentHandoffCacheHits,
      mouseEventsTotal: acc.mouseEventsTotal,
      mouseEventsEarlyOut: acc.mouseEventsEarlyOut,
      menuSwitchCount: acc.menuSwitchCount,
      maxMenuSwitchMs: acc.maxMenuSwitchMs,
      menuHitches: acc.menuHitches
    )
  }

  private static func formatSummaryLine(acc: WindowAccum, elapsedSec: CFTimeInterval) -> String {
    let fps = Double(acc.tickCount) / max(0.05, elapsedSec)
    let avg = acc.tickCount > 0 ? (acc.tickSumMs / Double(acc.tickCount)) : 0
    let p95 = percentile95(acc.tickSamples)
    let mousePerSec = Double(acc.mouseEventsTotal) / max(0.05, elapsedSec)
    let rss = currentResidentMemoryMB()
    return String(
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

  private func emitLine(tag: String, detail: String) {
    let relMs = (CACurrentMediaTime() - t0) * 1000.0
    let wallEpoch = Date().timeIntervalSince1970
    writerQueue.async { [weak self] in
      guard let self else { return }
      self.appendLineOnWriterQueue(wallEpoch: wallEpoch, relMs: relMs, tag: tag, detail: detail)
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
    let line = String(format: "%@ [%9.1fms] %-16s %@\n", ts, relMs, (tag as NSString).utf8String!, detail)
    guard let data = line.data(using: .utf8) else { return }

    if writerState.handle == nil {
      openHandleOnWriterQueue()
    }
    if writerState.bytesWritten + UInt64(data.count) > maxFileBytes {
      rotateOnWriterQueue()
    }
    if let handle = writerState.handle {
      do {
        try handle.write(contentsOf: data)
        writerState.bytesWritten += UInt64(data.count)
      } catch {
        try? handle.close()
        writerState.handle = nil
      }
    }
  }

  private func openHandleOnWriterQueue() {
    let url = writerState.logURL
    let fm = FileManager.default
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

  private func rotateOnWriterQueue() {
    try? writerState.handle?.close()
    writerState.handle = nil
    let url = writerState.logURL
    let backup = url.appendingPathExtension("1")
    let fm = FileManager.default
    try? fm.removeItem(at: backup)
    try? fm.moveItem(at: url, to: backup)
    fm.createFile(atPath: url.path, contents: nil)
    writerState.bytesWritten = 0
    openHandleOnWriterQueue()
  }
}
