import Foundation
import os
import PetCore
import QuartzCore
import XCTest
@testable import JaxBufferApp

/// Constructed and used only on the real backend worker queue.
private final class ReservationPlayer: DanceAudioPlaying {
  let playing: Bool
  let playAction: @Sendable () -> Void
  let finalCheck: @Sendable () -> Void
  let gains: OSAllocatedUnfairLock<[Float]>
  var numberOfLoops = 0
  var volume: Float = 0 { didSet { gains.withLock { [volume] in $0.append(volume) } } }
  var currentTime: TimeInterval { finalCheck(); return 0.04 }
  var deviceCurrentTime: TimeInterval { 100 }
  var isPlaying: Bool { playing }

  init(playing: Bool, gains: OSAllocatedUnfairLock<[Float]>, playAction: @escaping @Sendable () -> Void,
       finalCheck: @escaping @Sendable () -> Void) {
    self.playing = playing
    self.gains = gains
    self.playAction = playAction
    self.finalCheck = finalCheck
  }

  func prepareToPlay() -> Bool { true }
  func play(atTime time: TimeInterval) -> Bool { playAction(); return true }
  func stop() { volume = 0 }
}

/// Only transports commands. The coordinator decides acceptance, cancellation and timeouts.
private final class ControlledAudioBackend: AudioBackendControlling {
  private let commands = OSAllocatedUnfairLock(initialState: [AudioBackendCommand]())
  func submit(_ command: AudioBackendCommand) { commands.withLock { $0.append(command) } }

  var submitted: [AudioBackendCommand] { commands.withLock { $0 } }

  var preparations: [(AudioDance, AudioBackendReply)] {
    submitted.compactMap {
      if case .prepare(let dance, let reply) = $0 { return (dance, reply) }
      return nil
    }
  }

  var starts: [(UUID, TimeInterval?, AudioStartReply)] {
    submitted.compactMap {
      if case .schedule(let id, let time, let reply) = $0 { return (id, time, reply) }
      return nil
    }
  }

  var cancelled: [UUID] {
    submitted.compactMap {
      if case .cancel(let id) = $0 { return id }
      return nil
    }
  }

  var policy: AudioPolicy {
    submitted.compactMap {
      if case .policy(let policy) = $0 { return policy }
      return nil
    }.last ?? AudioPolicy()
  }

  @MainActor
  func prepared(_ index: Int = 0, success: Bool = true) throws {
    let reply = try XCTUnwrap(preparations.dropFirst(index).first?.1)
    let now = CACurrentMediaTime()
    reply(AudioBackendResult(started: now, completed: now, cached: true, succeeded: success))
  }
}

@MainActor
private final class AudioTestTime {
  var instant: TimeInterval = 0
  var timeouts: [@MainActor @Sendable () -> Void] = []

  func coordinator(_ backend: ControlledAudioBackend) -> NativeAudioPlayer {
    NativeAudioPlayer(backend: backend, now: { self.instant }) { delay, action in
      XCTAssertEqual(delay, 0.180, accuracy: 0.000_001)
      self.timeouts.append(action)
    }
  }
}

@MainActor
final class AudioBackendContractTests: XCTestCase {
  private let url = URL(fileURLWithPath: "/virtual/dance.m4a")

  private func snapshot(
    _ id: UUID, sequence: UInt64 = 1, generation: UInt64 = 1, playing: Bool = false,
    position: TimeInterval = 0, host: TimeInterval = 9.99
  ) -> AudioClockSnapshot {
    AudioClockSnapshot(sampleSequence: sequence, performanceID: id, backendGeneration: generation,
                       isActuallyPlaying: playing, sampledAudioTime: position, sampledHostTime: host, anchorHostTime: 10)
  }

  func testR2_06OnlyOneDecisionAt180msAndLateReadinessCannotWinEvenWithDelayedTimeout() throws {
    for (milliseconds, timerFirst, succeeds) in [(179, false, true), (180, false, true),
                                                 (180, true, false), (181, false, false)] {
      let backend = ControlledAudioBackend()
      let clock = AudioTestTime()
      let audio = clock.coordinator(backend)
      var decisions: [DancePreparation] = []
      let handle = try XCTUnwrap(audio.prepareDanceAsync(url: url, performanceID: UUID()) { decisions.append($0) })
      let timeout = try XCTUnwrap(clock.timeouts.first)
      clock.instant = Double(milliseconds) / 1000
      if timerFirst { timeout() }
      try backend.prepared()
      clock.instant = 0.200
      timeout()
      try backend.prepared()
      XCTAssertEqual(decisions.count, 1)
      XCTAssertTrue(backend.starts.isEmpty, "The image is still pending")
      switch try XCTUnwrap(decisions.first) {
      case .ready(let ready):
        XCTAssertTrue(succeeds)
        XCTAssertEqual(ready.id, handle.id)
        audio.scheduleDance(ready, atHostTime: 10) { _ in }
        audio.scheduleDance(ready, atHostTime: 11) { XCTAssertNil($0) }
        XCTAssertEqual(backend.starts.count, 1)
        XCTAssertEqual(backend.starts.first?.1, 10)
      case .timedOut:
        XCTAssertFalse(succeeds)
        XCTAssertEqual(backend.cancelled, [handle.id])
        audio.scheduleDance(handle) { XCTAssertNil($0) }
        XCTAssertTrue(backend.starts.isEmpty)
      default:
        XCTFail("Unexpected preparation decision")
      }
    }
  }

  func testWorkerMissedAnchorNeverPublishesAnInactiveTimerOrRevivesRevokedGain() async throws {
    enum Outcome: CaseIterable { case stopped, muted, cancelled, playing, mutedAtTimer }
    for outcome in Outcome.allCases {
      let now = OSAllocatedUnfairLock(initialState: 10.0)
      let gains = OSAllocatedUnfairLock(initialState: [Float]())
      let slot = OSAllocatedUnfairLock<AudioEngineBackend?>(initialState: nil)
      let track = AudioDance(request: AudioRequest(performanceID: UUID(), policyVersion: 0,
        asset: AudioAsset(url: url, assetRevision: 0, ownerActivationID: nil),
        channel: "dance", ignoreContextSilence: false), clock: AudioClockMailbox(),
        looping: false, diagnosticHighRateSampling: false)
      let backend = AudioEngineBackend(hostTime: { now.withLock { $0 } }) { _ in
        ReservationPlayer(playing: outcome != .stopped, gains: gains, playAction: {
          if outcome != .mutedAtTimer { now.withLock { $0 = 10.25 } }
        }, finalCheck: {
          if outcome == .mutedAtTimer { now.withLock { $0 = 10.25 } }
          if outcome == .muted || outcome == .mutedAtTimer {
            var mute = AudioPolicy()
            mute.version = 1
            mute.hardStop = 1  // master switch off, slider still nonzero
            slot.withLock { $0 }?.submit(.policy(mute))
          } else if outcome == .cancelled {
            slot.withLock { $0 }?.submit(.cancel(track.request.id))
          }
        })
      }
      slot.withLock { $0 = backend }
      let prepared = await withCheckedContinuation { continuation in
        backend.submit(.prepare(track) { continuation.resume(returning: $0.succeeded) })
      }
      XCTAssertTrue(prepared)
      let result = await withCheckedContinuation { continuation in
        backend.submit(.schedule(track.request.id, atHostTime: 10.08) { continuation.resume(returning: $0) })
      }
      if outcome == .mutedAtTimer {
        // The player was reserved on time. The first real timer callback revokes
        // the policy during its hardware read, immediately before restoring gain.
        XCTAssertEqual(result?.isActuallyPlaying, false)
        for _ in 0..<400 {
          if gains.withLock({ $0.count >= 2 }) { break }
          try await Task.sleep(for: .milliseconds(5))
        }
      }
      slot.withLock { $0 = nil }
      XCTAssertEqual(now.withLock { $0 }, 10.25)
      if outcome == .playing {
        XCTAssertEqual(result?.isActuallyPlaying, true)
        XCTAssertEqual(result?.sampledAudioTime, 0.04)
        XCTAssertEqual(gains.withLock { $0.last }, AudioPolicy().volume)
        backend.submit(.cancel(track.request.id))
      } else {
        if outcome != .mutedAtTimer { XCTAssertNil(result) }
        XCTAssertNil(track.clock.snapshot)
        XCTAssertTrue(track.clock.isCancelled)
        XCTAssertEqual(gains.withLock { $0 }, [0, 0])
      }
    }
  }

  func testDiagnosticDeviceSamplesDoNotQuantizeTheVisualClock() throws {
    let backend = ControlledAudioBackend()
    let audio = AudioTestTime().coordinator(backend)
    let id = UUID()
    let handle = try XCTUnwrap(audio.prepareAndStartDanceHandle(
      url: url, performanceID: id, diagnosticHighRateSampling: true))
    try backend.prepared()
    let track = try XCTUnwrap(backend.preparations.first?.0)
    var drift = AppDelegate.PerformanceDrift(fps: 60)
    var frames = Set<Int>()
    for tick in 0..<60 {
      let sequence = UInt64(tick * 50 / 60 + 1)
      let position = Double(sequence) / 50
      track.clock.publish(snapshot(id, sequence: sequence, playing: true, position: position, host: 10 + position))
      let elapsed = handle.effectiveAudioTime(atHostTime: 10.02 + Double(tick) / 60)
      let frame = Int((elapsed * 60 + 1e-8).rounded(.down))
      frames.insert(frame)
      let raw = try XCTUnwrap(handle.snapshot)
      XCTAssertEqual(raw.sampledAudioTime, position)
      XCTAssertTrue(drift.record(sample: raw, committedFrame: frame))
      XCTAssertTrue(drift.record(sample: raw, committedFrame: frame))
    }
    XCTAssertEqual(frames.count, 60)
    XCTAssertEqual(drift.errors.count, 50)
  }

  func testR2_07MuteAfterReservationImmediatelyDisarmsAndLateCallbackCannotReviveIt() throws {
    let backend = ControlledAudioBackend()
    let audio = AudioTestTime().coordinator(backend)
    let id = UUID()
    var anchors: [AudioClockSnapshot?] = []
    let handle = try XCTUnwrap(audio.prepareAndStartDanceHandle(url: url, performanceID: id) { anchors.append($0) })
    try backend.prepared()
    let track = try XCTUnwrap(backend.preparations.first?.0)
    let scheduled = try XCTUnwrap(backend.starts.first)
    let anchor = snapshot(id)
    track.clock.publish(anchor)
    scheduled.2(anchor)
    XCTAssertEqual(anchors, [anchor])
    XCTAssertFalse(handle.isPlaying)
    audio.apply(enabled: false, volume: 0.5)
    audio.apply(enabled: true, volume: 0.5)
    XCTAssertTrue(track.clock.isCancelled)
    XCTAssertFalse(backend.policy.allows(track.request))
    XCTAssertEqual(backend.cancelled, [handle.id])
    track.clock.publish(snapshot(id, sequence: 2, playing: true, host: 10))
    scheduled.2(anchor)
    handle.stop()
    XCTAssertNil(handle.snapshot)
    XCTAssertEqual(anchors.count, 1)
    XCTAssertEqual(backend.cancelled, [handle.id])
  }

  func testCancelDuringPrepareAndSamePerformanceIDReplacementDoNotCrossReservations() throws {
    let backend = ControlledAudioBackend()
    let clock = AudioTestTime()
    let audio = clock.coordinator(backend)
    let id = UUID()
    let first = try XCTUnwrap(audio.prepareAndStartDanceHandle(url: url, performanceID: id))
    first.cancel()
    let second = try XCTUnwrap(audio.prepareAndStartDanceHandle(url: url, performanceID: id))
    try backend.prepared()
    clock.timeouts[0]()
    XCTAssertTrue(backend.starts.isEmpty)
    try backend.prepared(1)
    first.stop()
    XCTAssertEqual(backend.cancelled, [first.id])
    XCTAssertEqual(backend.starts.map(\.0), [second.id])
    XCTAssertNotEqual(first.id, second.id)
  }

  func testExplicitExemptionSurvivesContextChangeButDoesNotBypassStageHide() throws {
    let backend = ControlledAudioBackend()
    let audio = AudioTestTime().coordinator(backend)
    let handle = try XCTUnwrap(audio.prepareAndStartDanceHandle(
      url: url, performanceID: UUID(), ignoreContextSilence: true, looping: true, diagnosticHighRateSampling: true
    ))
    audio.isContextSilenced = true
    try backend.prepared()
    let track = try XCTUnwrap(backend.preparations.first?.0)
    XCTAssertTrue(track.looping)
    XCTAssertEqual(track.sampleInterval, .milliseconds(20))
    XCTAssertTrue(backend.policy.allows(track.request))
    XCTAssertEqual(backend.starts.count, 1)
    XCTAssertNil(audio.startDance(url: url))
    audio.isStageHidden = true
    XCTAssertEqual(backend.cancelled, [handle.id])
    XCTAssertFalse(backend.policy.allows(track.request))
    XCTAssertNil(audio.startDance(url: url, ignoreContextSilence: true))
  }

  func testLegacyViewHoldsFirstFrameWithoutInventingDeviceSamplesAndReleasesOnTimeout() throws {
    let backend = ControlledAudioBackend()
    let time = AudioTestTime()
    let audio = time.coordinator(backend)
    let handle = try XCTUnwrap(audio.startDance(url: url))
    XCTAssertTrue(handle.isPlaying, "The legacy view would otherwise advance before the anchor and then rewind")
    XCTAssertNil(handle.snapshot)
    XCTAssertEqual(handle.currentTime, 0)
    time.instant = 0.18
    try XCTUnwrap(time.timeouts.first)()
    XCTAssertFalse(handle.isPlaying)
    try backend.prepared()
    XCTAssertTrue(backend.starts.isEmpty)
    XCTAssertNil(handle.snapshot)
  }

  func testR2_08BluetoothChangeAndStolenVoiceCompletionsCannotPauseNewGraph() throws {
    let effect = AudioEffect(
      request: AudioRequest(performanceID: UUID(), policyVersion: 0,
                            asset: AudioAsset(url: url, assetRevision: 0, ownerActivationID: nil),
                            channel: "foley", ignoreContextSilence: false),
      volumeScale: 1, rate: 1
    )
    var pool = AudioVoicePool()
    pool.phase = .running
    let first = pool.allocate(effect)
    for _ in 1..<4 { _ = pool.allocate(effect) }
    let replacement = pool.allocate(effect)
    XCTAssertEqual(first.slot, replacement.slot)
    XCTAssertNotEqual(first.voicePlaybackID, replacement.voicePlaybackID)
    XCTAssertNil(pool.complete(first, at: 1))
    XCTAssertEqual(pool.activeVoiceCount, 4)
    let old = pool.voices
    let firstChange = pool.configurationChanged(at: 2)
    let lastChange = pool.configurationChanged(at: 2.01)
    XCTAssertNotEqual(pool.phase, .recovering(firstChange))
    XCTAssertEqual(pool.phase, .recovering(lastChange))
    XCTAssertTrue(lastChange.restart)
    pool.phase = .running
    let current = pool.allocate(effect)
    XCTAssertNotEqual(current.backendGeneration, replacement.backendGeneration)
    for stale in old { XCTAssertNil(pool.complete(stale, at: 3)) }
    XCTAssertEqual(pool.activeVoiceCount, 1)
    let ticket = try XCTUnwrap(pool.complete(current, at: 4))
    XCTAssertFalse(pool.canPause(ticket, at: 9.999))
    XCTAssertTrue(pool.canPause(ticket, at: 10))
    let next = pool.allocate(effect)
    XCTAssertFalse(pool.canPause(ticket, at: 11))
    let fresh = try XCTUnwrap(pool.complete(next, at: 5))
    XCTAssertFalse(pool.canPause(ticket, at: 11))
    XCTAssertTrue(pool.canPause(fresh, at: 11))
    pool.phase = .paused
    XCTAssertFalse(pool.configurationChanged(at: 5).restart)
    XCTAssertFalse(pool.configurationChanged(at: 5).restart, "A route-change burst must not wake an idle engine")
    XCTAssertFalse(pool.canPause(fresh, at: 11))
  }

  func testDeviceAnchorUsesBracketMidpointAndRejectsMissedWindows() throws {
    let anchor = try XCTUnwrap(AudioStartAnchor(before: 7, deviceNow: 122, after: 7.006, target: 7.050))
    XCTAssertEqual(anchor.hostTime, 7.050)
    XCTAssertEqual(anchor.deviceTime, 122.047, accuracy: 1e-9)
    XCTAssertNil(AudioStartAnchor(before: 7, deviceNow: 122, after: 7.006, target: 7.005))
    XCTAssertNil(AudioStartAnchor(before: 7, deviceNow: .nan, after: 7.006, target: nil))

    let backend = ControlledAudioBackend()
    let audio = AudioTestTime().coordinator(backend)
    var received: [AudioClockSnapshot?] = []
    let handle = try XCTUnwrap(audio.prepareAndStartDanceHandle(url: url, performanceID: UUID()) { received.append($0) })
    try backend.prepared()
    let scheduled = try XCTUnwrap(backend.starts.first)
    scheduled.2(nil)
    XCTAssertEqual(received, [nil])
    XCTAssertEqual(backend.cancelled, [handle.id])
    XCTAssertFalse(handle.isPlaying)
  }

  func testClockUsesMonotonicReadsAndRejectsStaleSamplesWithoutSynthesizingDiagnosticEvidence() {
    let id = UUID()
    let clock = AudioClockMailbox()
    let initial = snapshot(id)
    clock.publish(initial)
    XCTAssertEqual(initial.effectiveAudioTime(atHostTime: 9.9), 0)
    XCTAssertEqual(initial.effectiveAudioTime(atHostTime: 12), 0)
    let live = snapshot(id, sequence: 2, playing: true, position: 0.1, host: 10.1)
    clock.publish(live)
    XCTAssertEqual(clock.read(at: 10.19, samplesOnly: false), 0.19, accuracy: 0.0001)
    clock.publish(snapshot(id, sequence: 3, playing: true, position: 0.16, host: 10.2))
    XCTAssertEqual(clock.read(at: 10.2, samplesOnly: false), 0.19, accuracy: 0.0001)
    clock.publish(live)
    clock.publish(snapshot(id, sequence: 4, generation: 0))
    clock.publish(snapshot(UUID(), sequence: 5))
    XCTAssertEqual(clock.snapshot?.sampleSequence, 3)
    let diagnostic = AudioClockMailbox()
    diagnostic.publish(live)
    XCTAssertEqual(diagnostic.read(at: 10.98, samplesOnly: true), 0.1)
    XCTAssertEqual(diagnostic.snapshot, live)
  }


  func testUnloadStopsOwnedVoicesAndReminderDanceButKeepsUnrelatedDance() throws {
    let backend = ControlledAudioBackend()
    let audio = AudioTestTime().coordinator(backend)
    let root = try XCTUnwrap(AppRuntimeBootstrap.locatePluginPacksDirectory())
    let pack = root.appendingPathComponent("buffer_charge")
    audio.preloadPluginAudio(owner: "buffer_charge", audioMap: ["cue": "audio/clay_buffer_swallow.wav"], baseDirectory: pack)
    audio.preloadPluginAudio(owner: "wellness_reminder", audioMap: [:], baseDirectory: root)
    let bufferID = try XCTUnwrap(audio.ownerActivationID(for: "buffer_charge"))
    let reminderID = try XCTUnwrap(audio.ownerActivationID(for: "wellness_reminder"))
    let dance = try XCTUnwrap(audio.prepareAndStartDanceHandle(
      url: url, performanceID: UUID(), ownerActivationID: reminderID
    ))
    try backend.prepared()
    XCTAssertTrue(audio.playPluginAudio(owner: "buffer_charge", cueKey: "cue"))
    let effect = try XCTUnwrap(backend.submitted.compactMap { command -> AudioEffect? in
      if case .play(let effect, _) = command { return effect }
      return nil
    }.first)
    XCTAssertEqual(effect.request.ownerActivationID, bufferID)
    XCTAssertTrue(backend.policy.allows(effect.request))
    audio.unloadPluginAudio(owner: "buffer_charge")
    XCTAssertFalse(backend.policy.allows(effect.request))
    XCTAssertFalse(audio.playPluginAudio(owner: "buffer_charge", cueKey: "cue"))
    XCTAssertEqual(audio.loadedPluginAudioCount(owner: "buffer_charge"), 0)
    XCTAssertTrue(backend.cancelled.isEmpty)
    audio.unloadPluginAudio(owner: "wellness_reminder")
    XCTAssertEqual(backend.cancelled, [dance.id])
    XCTAssertNil(audio.prepareAndStartDanceHandle(url: url, performanceID: UUID(), ownerActivationID: reminderID))
    XCTAssertNotNil(audio.startDance(url: url))
    try backend.prepared(1)
    XCTAssertEqual(backend.starts.count, 2)
    XCTAssertEqual(backend.preparations.last?.0.sampleInterval, .milliseconds(100))
  }

  func testP006OldPrewarmCannotPublishAfterNewReadRevisionOrOwnerRemount() throws {
    let cache = AudioByteCache()
    let owner = UUID()
    var policy = AudioPolicy()
    policy.owners["demo"] = owner
    cache.update(policy)
    let old = AudioAsset(url: url, assetRevision: 0, ownerActivationID: owner)
    let job = try XCTUnwrap(cache.begin(old, speculative: true))
    XCTAssertNil(cache.begin(old, speculative: true))
    let immediate = try XCTUnwrap(cache.begin(old, speculative: false))
    XCTAssertNil(cache.publish(Data([1]), for: old, token: job))
    XCTAssertEqual(cache.publish(Data([2]), for: old, token: immediate), Data([2]))
    let builtIn = AudioAsset(url: url, assetRevision: 0, ownerActivationID: nil)
    let slow = try XCTUnwrap(cache.begin(builtIn, speculative: true))
    policy.assetRevision += 1
    cache.update(policy)
    XCTAssertNil(cache.cached(old))
    XCTAssertNil(cache.publish(Data([3]), for: builtIn, token: slow))
    let next = AudioAsset(url: url, assetRevision: 1, ownerActivationID: owner)
    let detached = try XCTUnwrap(cache.begin(next, speculative: true))
    policy.owners["demo"] = UUID()
    cache.update(policy)
    XCTAssertNil(cache.publish(Data([4]), for: next, token: detached))
    XCTAssertNil(cache.cached(next))
    XCTAssertNil(cache.begin(next, speculative: true))
  }

  func testBundledWAVResamplingPreservesDurationAndUsesOnePCMFormat() async throws {
    let backend = AudioEngineBackend()
    let plugin = try XCTUnwrap(AppRuntimeBootstrap.locatePluginPacksDirectory())
    let builtIn = try XCTUnwrap(AppRuntimeBootstrap.locateBuiltInPackDirectory())
    let roots = [builtIn.appendingPathComponent("audio/foley")] +
      ["buffer_charge", "mini_game", "wellness_reminder"].map { plugin.appendingPathComponent("\($0)/audio") }
    let urls = try roots.flatMap { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
      .filter { $0.pathExtension == "wav" }
    XCTAssertEqual(urls.count, 15)
    var size = 0
    for url in urls {
      let decoded = await backend.pcmInfo(for: url)
      let info = try XCTUnwrap(decoded, url.lastPathComponent)
      XCTAssertEqual(info.channels, 1)
      XCTAssertTrue(info.float32)
      XCTAssertEqual(info.sampleRate, 44_100)
      size += info.frames * MemoryLayout<Float>.stride
      if url.lastPathComponent == "clay_buffer_swallow.wav" {
        // Independent source fixture: 5,072 signed 16-bit mono samples at 22,050 Hz.
        XCTAssertEqual(info.frames, 10_144)
        XCTAssertEqual(Double(info.frames) / info.sampleRate, 5072.0 / 22_050, accuracy: 1e-9)
      }
    }
    // The 15 WAV headers specify 108,087 frames after conversion (432.348 kB, 422.215 KiB).
    XCTAssertEqual(size, 432_348)
  }

  func testRealBackendDispatchAndConverterNeverTouchHardwareOnMain() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let logger = PetPerfLogger(logURL: directory.appendingPathComponent("perf.log"), summaryIntervalSeconds: .infinity)
    let backend = AudioEngineBackend(logger: logger, silentDiagnostics: true)
    let audio = NativeAudioPlayer(backend: backend, logger: logger)
    let builtin = try XCTUnwrap(AppRuntimeBootstrap.locateBuiltInPackDirectory())
    let plugin = try XCTUnwrap(AppRuntimeBootstrap.locatePluginPacksDirectory())
    audio.preloadFoleyAssets(baseDirectories: [builtin])
    audio.preloadPluginAudio(owner: "demo", audioMap: ["cue": "audio/clay_buffer_swallow.wav"],
                             baseDirectory: plugin.appendingPathComponent("buffer_charge"))
    // Exercise failed preparation and real device dispatch with all output volumes forced to zero.
    let missing = directory.appendingPathComponent("missing.m4a")
    let result = await withCheckedContinuation { continuation in
      audio.prepareDanceAsync(url: missing, performanceID: UUID()) { continuation.resume(returning: $0) }
    }
    if case .unavailable = result {} else { XCTFail("A missing file must fail preparation") }
    XCTAssertTrue(audio.playFoley(.poke, nowMs: 12))
    XCTAssertFalse(audio.playFoley(.poke, nowMs: 50))
    XCTAssertTrue(audio.playPluginAudio(owner: "demo", cueKey: "cue"))
    let info = await backend.pcmInfo(for: builtin.appendingPathComponent(PetFoleyCue.poke.relativeAssetPath))
    XCTAssertNotNil(info)
    audio.stopAll()
    for _ in 0..<100 where logger.snapshotStats().audioDispatches < 3 {
      try await Task.sleep(for: .milliseconds(5))
    }
    let stats = logger.snapshotStats()
    XCTAssertEqual(stats.audioDispatches, 3)
    XCTAssertEqual(stats.asyncStageCount, 3)
    XCTAssertGreaterThan(stats.maxAudioBackendPrepareMs, 0)
    XCTAssertEqual(stats.mainAudioHwCalls, 0)
    logger.flushSynchronouslyForTesting()
    let lines = try String(contentsOf: logger.logURL, encoding: .utf8)
    XCTAssertTrue(lines.contains("channel=foley"))
    XCTAssertTrue(lines.contains("channel=plugin.demo"))
    XCTAssertTrue(lines.contains("channel=dance"))
    XCTAssertFalse(lines.contains("ASYNC.INVALID"))
  }
}
