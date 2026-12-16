import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import os
import QuartzCore

/// All host times are monotonic seconds in the CACurrentMediaTime domain.
struct AudioClockSnapshot: Equatable, Sendable {
  let sampleSequence: UInt64
  let performanceID: UUID
  let backendGeneration: UInt64
  let isActuallyPlaying: Bool
  let sampledAudioTime: TimeInterval
  let sampledHostTime: TimeInterval
  let anchorHostTime: TimeInterval

  func effectiveAudioTime(atHostTime now: TimeInterval) -> TimeInterval {
    guard now >= anchorHostTime else { return 0 }
    guard isActuallyPlaying else { return sampledAudioTime }
    return sampledAudioTime + max(0, now - max(sampledHostTime, anchorHostTime))
  }
}

/// The device and CATransaction clocks have different epochs. Bound the measurement
/// with two host samples and use their midpoint, never the dispatch time.
struct AudioStartAnchor: Equatable, Sendable {
  let hostTime: TimeInterval
  let deviceTime: TimeInterval

  init?(before: TimeInterval, deviceNow: TimeInterval, after: TimeInterval, target: TimeInterval?) {
    hostTime = target ?? (after + 0.080)
    deviceTime = deviceNow + (hostTime - (before + after) / 2)
    guard before <= after, hostTime.isFinite, deviceTime.isFinite, hostTime > after else { return nil }
  }
}

/// Revocation and the final gain write are serialized. Never prepare, play, stop,
/// dispatch or deliver callbacks under the mailbox lock.
final class AudioClockMailbox: Sendable {
  private struct State: Sendable {
    var sample: AudioClockSnapshot?
    var lastRead: TimeInterval = 0
    var cancelled = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  var snapshot: AudioClockSnapshot? { state.withLock { $0.sample } }
  var isCancelled: Bool { state.withLock { $0.cancelled } }

  func drivesTimeline(holdFirstFrame: Bool) -> Bool {
    state.withLock { state in
      guard !state.cancelled else { return false }
      guard let sample = state.sample else { return holdFirstFrame }
      return sample.isActuallyPlaying || (holdFirstFrame && sample.sampledHostTime < sample.anchorHostTime)
    }
  }

  func publish(_ sample: AudioClockSnapshot) {
    state.withLock { state in
      guard !state.cancelled else { return }
      if let previous = state.sample {
        guard previous.performanceID == sample.performanceID,
              previous.backendGeneration == sample.backendGeneration,
              previous.sampleSequence < sample.sampleSequence,
              previous.sampledHostTime <= sample.sampledHostTime else { return }
      }
      state.sample = sample
    }
  }

  func read(at now: TimeInterval, samplesOnly: Bool) -> TimeInterval {
    state.withLock { state in
      guard let sample = state.sample else { return state.lastRead }
      if samplesOnly { return sample.sampledAudioTime }
      let value = sample.effectiveAudioTime(atHostTime: now)
      state.lastRead = max(state.lastRead, value)
      return state.lastRead
    }
  }

  fileprivate func applyGain(_ gain: Float, to player: any DanceAudioPlaying) -> Bool {
    state.withLockUnchecked { state in
      guard !state.cancelled else { return false }
      player.volume = gain
      return true
    }
  }

  @discardableResult
  func revoke() -> Bool {
    state.withLock { state in
      guard !state.cancelled else { return false }
      state.cancelled = true
      state.sample = nil
      return true
    }
  }
}

struct AudioPlaybackHandle: Sendable {
  let id: UUID
  private let clock: AudioClockMailbox
  private let holdFirstFrame: Bool
  private let onCancel: @Sendable () -> Void

  init(id: UUID, clock: AudioClockMailbox, onCancel: @escaping @Sendable () -> Void) {
    self.id = id
    self.clock = clock
    self.holdFirstFrame = false
    self.onCancel = onCancel
  }

  /// The legacy renderer advances by dt whenever isPlaying is false. Hold frame zero
  /// until the real device clock starts, or release to dt on timeout/failure. This
  /// never publishes a synthetic sample, and the two-phase API needs no such adapter.
  init(holdingFirstFrameOf handle: AudioPlaybackHandle) {
    id = handle.id
    clock = handle.clock
    holdFirstFrame = true
    onCancel = handle.onCancel
  }

  var snapshot: AudioClockSnapshot? { clock.snapshot }
  var isPlaying: Bool { clock.drivesTimeline(holdFirstFrame: holdFirstFrame) }
  var currentTime: TimeInterval { effectiveAudioTime(atHostTime: CACurrentMediaTime()) }
  func effectiveAudioTime(atHostTime now: TimeInterval) -> TimeInterval {
    clock.read(at: now, samplesOnly: false)
  }
  func stop() { cancel() }
  func cancel() {
    if clock.revoke() { onCancel() }
  }
}

struct AudioAsset: Hashable, Sendable {
  let url: URL
  let assetRevision: UInt64
  let ownerActivationID: UUID?
}

struct AudioRequest: Sendable {
  let id = UUID()
  let performanceID: UUID
  let policyVersion: UInt64
  let asset: AudioAsset
  let channel: String
  let ignoreContextSilence: Bool
  var ownerActivationID: UUID? { asset.ownerActivationID }
}

/// A mute followed by an unmute must not authorize work admitted before the mute.
/// Soft revocations leave explicit music alone, and ownership is independent of policy changes.
struct AudioPolicy: Sendable {
  var version: UInt64 = 0
  var hardStop: UInt64 = 0
  var contextStop: UInt64 = 0
  var channelStops: [String: UInt64] = [:]
  var owners: [String: UUID] = [:]
  var assetRevision: UInt64 = 0
  var volume: Float = 0.55
  var suppressOutput = false

  func owns(_ asset: AudioAsset) -> Bool {
    asset.assetRevision == assetRevision &&
      (asset.ownerActivationID.map { owners.values.contains($0) } ?? true)
  }

  func allows(_ request: AudioRequest) -> Bool {
    request.policyVersion >= hardStop &&
      (request.ignoreContextSilence || request.policyVersion >= contextStop) &&
      request.policyVersion >= (channelStops[request.channel] ?? 0) &&
      owns(request.asset)
  }
}

struct AudioEffect: Sendable {
  let request: AudioRequest
  let volumeScale: Float
  let rate: Float
}

struct AudioDance: Sendable {
  let request: AudioRequest
  let clock: AudioClockMailbox
  let looping: Bool
  let diagnosticHighRateSampling: Bool
  var sampleInterval: DispatchTimeInterval { .milliseconds(diagnosticHighRateSampling ? 20 : 100) }
}

struct AudioBackendResult: Sendable {
  let started: TimeInterval
  let completed: TimeInterval
  let cached: Bool
  let succeeded: Bool
}

typealias AudioBackendReply = @MainActor @Sendable (AudioBackendResult) -> Void
typealias AudioStartReply = @MainActor @Sendable (AudioClockSnapshot?) -> Void

enum AudioBackendCommand: Sendable {
  case policy(AudioPolicy)
  case preload([AudioAsset], @MainActor @Sendable (Set<AudioAsset>) -> Void)
  case prewarm(AudioAsset)
  case play(AudioEffect, AudioBackendReply)
  case prepare(AudioDance, AudioBackendReply)
  case schedule(UUID, atHostTime: TimeInterval?, AudioStartReply)
  case cancel(UUID)
}

protocol AudioBackendControlling: Sendable {
  /// Never waits for a hardware queue. Revocations take effect at submission.
  func submit(_ command: AudioBackendCommand)
}

/// A single publication point for both cold starts and speculative reads (P0-06).
/// PCM and device objects never enter this store.
final class AudioByteCache: Sendable {
  private struct State: Sendable {
    var policy = AudioPolicy()
    var data: [AudioAsset: Data] = [:]
    var inFlight: [AudioAsset: UUID] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  var policy: AudioPolicy { state.withLock { $0.policy } }

  /// Policy -> reservation is the only lock order. Do not release either between
  /// checking the stop epochs and setting gain, even for an already audible track.
  fileprivate func applyGain(for track: AudioDance, to player: any DanceAudioPlaying, silent: Bool) -> Bool {
    state.withLockUnchecked { state in
      let policy = state.policy
      guard !policy.suppressOutput, policy.allows(track.request) else { return false }
      return track.clock.applyGain(silent ? 0 : min(1, max(0, policy.volume)), to: player)
    }
  }

  func update(_ policy: AudioPolicy) {
    state.withLock { state in
      if state.policy.assetRevision != policy.assetRevision || state.policy.owners != policy.owners {
        state.data = state.data.filter { policy.owns($0.key) }
        state.inFlight = state.inFlight.filter { policy.owns($0.key) }
      }
      state.policy = policy
    }
  }

  func cached(_ key: AudioAsset) -> Data? { state.withLock { $0.data[key] } }

  func begin(_ key: AudioAsset, speculative: Bool) -> UUID? {
    state.withLock { state in
      guard state.policy.owns(key), state.data[key] == nil,
            !speculative || state.inFlight[key] == nil else { return nil }
      let token = UUID()
      state.inFlight[key] = token
      return token
    }
  }

  @discardableResult
  func publish(_ data: Data?, for key: AudioAsset, token: UUID) -> Data? {
    state.withLock { state in
      guard state.policy.owns(key), state.inFlight[key] == token else { return nil }
      state.inFlight.removeValue(forKey: key)
      guard let data, !data.isEmpty else { return nil }
      if state.data.count >= 16, let victim = state.data.keys.first {
        state.data.removeValue(forKey: victim)
      }
      state.data[key] = data
      return data
    }
  }

  func prewarm(_ key: AudioAsset) {
    guard let token = begin(key, speculative: true) else { return }
    DispatchQueue.global(qos: .utility).async { [self] in
      publish(try? Data(contentsOf: key.url), for: key, token: token)
    }
  }

  func load(_ key: AudioAsset) -> Data? {
    // A hardware request supersedes a concurrent, lower-priority prewarm without waiting on it.
    guard let token = begin(key, speculative: false) else { return cached(key) }
    return publish(try? Data(contentsOf: key.url), for: key, token: token)
  }
}

/// The queue owns this value. A callback is a receipt for one allocation, never for a slot.
struct AudioVoicePool {
  static let capacity = 4
  struct Recovery: Equatable, Sendable {
    let generation: UInt64
    let restart: Bool
  }
  enum Phase: Equatable {
    case cold, running, paused, recovering(Recovery)
  }
  struct Voice: Sendable {
    let slot: Int
    let voicePlaybackID = UUID()
    let backendGeneration: UInt64
    let effect: AudioEffect
  }
  struct IdleTicket: Equatable, Sendable {
    let backendGeneration: UInt64
    let activeVoiceCount: Int
    let lastCompletedAt: TimeInterval
  }

  private(set) var backendGeneration: UInt64 = 1
  private(set) var voices: [Voice] = []
  private(set) var lastCompletedAt: TimeInterval = 0
  var phase = Phase.cold
  var activeVoiceCount: Int { voices.count }

  mutating func allocate(_ effect: AudioEffect) -> Voice {
    let slot = (0..<Self.capacity).first { index in !voices.contains { $0.slot == index } }
      ?? voices.removeFirst().slot
    let voice = Voice(slot: slot, backendGeneration: backendGeneration, effect: effect)
    voices.append(voice)
    return voice
  }

  mutating func complete(_ voice: Voice, at now: TimeInterval) -> IdleTicket? {
    guard voice.backendGeneration == backendGeneration,
          let i = voices.firstIndex(where: { $0.voicePlaybackID == voice.voicePlaybackID }) else { return nil }
    voices.remove(at: i)
    lastCompletedAt = now
    return idleTicket
  }

  var idleTicket: IdleTicket? {
    guard voices.isEmpty else { return nil }
    return IdleTicket(backendGeneration: backendGeneration, activeVoiceCount: activeVoiceCount,
                      lastCompletedAt: lastCompletedAt)
  }

  func canPause(_ ticket: IdleTicket, at now: TimeInterval) -> Bool {
    ticket == idleTicket && now >= ticket.lastCompletedAt + 6
  }

  mutating func configurationChanged(at now: TimeInterval) -> Recovery {
    let restart: Bool
    switch phase {
    case .paused: restart = false
    case .recovering(let previous): restart = previous.restart
    case .running, .cold: restart = true
    }
    backendGeneration &+= 1
    voices.removeAll(keepingCapacity: true)
    lastCompletedAt = now
    let recovery = Recovery(generation: backendGeneration, restart: restart)
    phase = .recovering(recovery)
    return recovery
  }
}

private enum ShortAudio {
  static let sampleRate = 44_100.0

  static func format() -> AVAudioFormat {
    AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
  }

  static func decode(_ url: URL) -> AVAudioPCMBuffer? {
    guard let file = try? AVAudioFile(forReading: url), file.length > 0,
          file.processingFormat.sampleRate > 0, file.processingFormat.channelCount > 0 else { return nil }
    let input = file.processingFormat
    // Bound allocations for malformed or oversized external packs.
    let frames = (Double(file.length) * sampleRate / input.sampleRate).rounded()
    guard (1...(sampleRate * 10)).contains(frames),
          file.length <= 4_000_000, input.channelCount <= 8,
          let source = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(file.length)),
          (try? file.read(into: source)) != nil, source.frameLength > 0 else { return nil }
    let output = format()
    if input == output { return source }
    guard let converter = AVAudioConverter(from: input, to: output),
          let result = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
    converter.primeMethod = .none
    // The converter may ask for input again to flush the resampler. Never feed the file twice.
    let inputOnce = OSAllocatedUnfairLock<AVAudioPCMBuffer?>(uncheckedState: source)
    var error: NSError?
    let status = converter.convert(to: result, error: &error) { _, status in
      let buffer = inputOnce.withLockUnchecked { value in
        defer { value = nil }
        return value
      }
      status.pointee = buffer == nil ? .endOfStream : .haveData
      return buffer
    }
    guard status != .error, result.frameLength == result.frameCapacity else { return nil }
    return result
  }
}

private final class EffectsGraph {
  /// AVAudioPlayerNode.init raises an Objective-C exception if the system component
  /// registry is unavailable. Probe before constructing the graph (also after a route loss).
  static func canConstruct() -> Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var output = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout.size(ofValue: output))
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &output) == noErr,
          output != kAudioObjectUnknown else { return false }
    var speed = AudioComponentDescription(
      componentType: kAudioUnitType_FormatConverter, componentSubType: kAudioUnitSubType_Varispeed,
      componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0
    )
    return AudioComponentFindNext(nil, &speed) != nil
  }

  struct Lane {
    let player = AVAudioPlayerNode()
    let speed = AVAudioUnitVarispeed()
  }

  let id = UUID()
  let engine = AVAudioEngine()
  let lanes = (0..<AudioVoicePool.capacity).map { _ in Lane() }
  private var observer: NSObjectProtocol?

  init(onChange: @escaping @Sendable (UUID) -> Void) {
    let format = ShortAudio.format()
    let mixer = engine.mainMixerNode
    for lane in lanes {
      engine.attach(lane.player)
      engine.attach(lane.speed)
      engine.connect(lane.player, to: lane.speed, format: format)
      engine.connect(lane.speed, to: mixer, format: format)
    }
    observer = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
    ) { [id] _ in onChange(id) }
  }

  func start() -> Bool {
    let output = engine.outputNode.outputFormat(forBus: 0)
    guard output.sampleRate > 0, output.channelCount > 0 else { return false }
    do {
      engine.prepare()
      try engine.start()
      return engine.isRunning
    } catch {
      return false
    }
  }

  func stop() {
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
    lanes.forEach { $0.player.stop() }
    engine.stop()
  }
}

protocol DanceAudioPlaying: AnyObject {
  var numberOfLoops: Int { get set }
  var volume: Float { get set }
  var currentTime: TimeInterval { get }
  var deviceCurrentTime: TimeInterval { get }
  var isPlaying: Bool { get }
  func prepareToPlay() -> Bool
  func play(atTime time: TimeInterval) -> Bool
  func stop()
}

extension AVAudioPlayer: DanceAudioPlaying {}

/// All AVFoundation state, including teardown, is confined to the worker's serial queue.
final class AudioEngineBackend: AudioBackendControlling {
  private let worker: Worker
  private let reservation = OSAllocatedUnfairLock<(id: UUID, clock: AudioClockMailbox)?>(initialState: nil)

  typealias DancePlayerFactory = @Sendable (AudioAsset) -> (any DanceAudioPlaying)?

  init(logger: PetPerfLogger = .shared, silentDiagnostics: Bool = false,
       hostTime: @escaping @Sendable () -> TimeInterval = { CACurrentMediaTime() },
       dancePlayerFactory: DancePlayerFactory? = nil) {
    worker = Worker(logger: logger, silentDiagnostics: silentDiagnostics || CommandLine.arguments.contains("--diag-performances"),
                    hostTime: hostTime, dancePlayerFactory: dancePlayerFactory)
  }

  deinit {
    let worker = worker
    worker.queue.async { worker.shutdown() }
  }

  func submit(_ command: AudioBackendCommand) {
    switch command {
    case .policy(let policy):
      // Publish before enqueuing: prepareToPlay can still be blocked in the driver.
      worker.cache.update(policy)
    case .prepare(let track, _):
      reservation.withLock { $0 = (track.request.id, track.clock) }
    case .cancel(let id):
      // A direct backend cancellation must also take effect while play(atTime:) is blocked.
      let clock = reservation.withLock { active -> AudioClockMailbox? in
        guard active?.id == id else { return nil }
        defer { active = nil }
        return active?.clock
      }
      clock?.revoke()
    case .prewarm(let asset):
      worker.cache.prewarm(asset)
      return
    default:
      break
    }
    worker.queue.async { [worker] in worker.execute(command) }
  }

  /// Inspect the real converter without transferring AVAudioPCMBuffer across isolation domains.
  func pcmInfo(for url: URL) async -> (frames: Int, sampleRate: Double, channels: Int, float32: Bool)? {
    await withCheckedContinuation { continuation in
      worker.queue.async { [worker] in
        worker.hardwareBoundary()
        let info = ShortAudio.decode(url).map {
          (Int($0.frameLength), $0.format.sampleRate, Int($0.format.channelCount), $0.format.commonFormat == .pcmFormatFloat32)
        }
        continuation.resume(returning: info)
      }
    }
  }

  /// Only queue and cache are accessed from submit(). No device is constructed during init.
  private final class Worker: @unchecked Sendable {
    let queue = DispatchQueue(label: "top.jaxcn.jaxbuffer.audio", qos: .userInteractive, autoreleaseFrequency: .workItem)
    let cache = AudioByteCache()
    private let logger: PetPerfLogger
    private let silentDiagnostics: Bool
    private let hostTime: @Sendable () -> TimeInterval
    private let dancePlayerFactory: DancePlayerFactory?
    private var pcm: [AudioAsset: AVAudioPCMBuffer] = [:]
    private var graph: EffectsGraph?
    private var pool = AudioVoicePool()
    private var idleWork: DispatchWorkItem?
    private var recoveryWork: DispatchWorkItem?
    private var oneShots: [UUID: (AudioEffect, AVAudioPlayer)] = [:]
    private var dance: DanceSession?

    init(logger: PetPerfLogger, silentDiagnostics: Bool, hostTime: @escaping @Sendable () -> TimeInterval,
         dancePlayerFactory: DancePlayerFactory?) {
      self.hostTime = hostTime
      self.dancePlayerFactory = dancePlayerFactory
      self.logger = logger
      self.silentDiagnostics = silentDiagnostics
    }

    func hardwareBoundary() {
      logger.recordAudioHardwareCall()
      dispatchPrecondition(condition: .onQueue(queue))
    }

    func execute(_ command: AudioBackendCommand) {
      dispatchPrecondition(condition: .onQueue(queue))
      switch command {
      case .policy:
        applyPolicy()
      case .preload(let assets, let reply):
        var failed: Set<AudioAsset> = []
        for asset in assets where buffer(for: asset) == nil { failed.insert(asset) }
        DispatchQueue.main.async { [failed] in reply(failed) }
      case .play(let effect, let reply):
        let asset = effect.request.asset
        let wav = asset.url.pathExtension.lowercased() == "wav"
        let cached = wav ? pcm[asset] != nil : cache.cached(asset) != nil
        measure(cached: cached, reply: reply) {
          guard outputAllowed(effect.request) else { return false }
          return wav ? playEffect(effect) : playOneShot(effect)
        }
      case .prepare(let track, let reply):
        measure(cached: cache.cached(track.request.asset) != nil, reply: reply) { prepare(track) }
      case .schedule(let id, let target, let reply):
        let snapshot = schedule(id, target: target)
        DispatchQueue.main.async { reply(snapshot) }
      case .cancel(let id):
        if dance?.track.request.id == id { stopDance() }
      case .prewarm:
        break
      }
    }

    private func measure(cached: Bool, reply: @escaping AudioBackendReply, work: () -> Bool) {
      let start = CACurrentMediaTime()
      let success = work()
      let result = AudioBackendResult(started: start, completed: CACurrentMediaTime(), cached: cached, succeeded: success)
      DispatchQueue.main.async { reply(result) }
    }

    private func outputAllowed(_ request: AudioRequest) -> Bool {
      let policy = cache.policy
      return !policy.suppressOutput && policy.allows(request)
    }

    private func volume(_ scale: Float = 1) -> Float {
      silentDiagnostics ? 0 : min(1, max(0, cache.policy.volume * scale))
    }

    private func buffer(for asset: AudioAsset) -> AVAudioPCMBuffer? {
      guard cache.policy.owns(asset) else { return nil }
      if let cached = pcm[asset] { return cached }
      hardwareBoundary()
      guard let decoded = ShortAudio.decode(asset.url), cache.policy.owns(asset) else { return nil }
      pcm[asset] = decoded
      return decoded
    }

    private func applyPolicy() {
      let policy = cache.policy
      pcm = pcm.filter { policy.owns($0.key) }
      if let session = dance {
        if !valid(session.track) { stopDance() }
        else if session.audible {
          hardwareBoundary()
          if !restoreGain(session) { stopDance() }
        }
      }
      for voice in pool.voices {
        hardwareBoundary()
        if outputAllowed(voice.effect.request) {
          graph?.lanes[voice.slot].player.volume = volume(voice.effect.volumeScale)
        } else {
          graph?.lanes[voice.slot].player.stop()
          finished(voice)
        }
      }
      for (id, (effect, player)) in oneShots {
        hardwareBoundary()
        if outputAllowed(effect.request) {
          player.volume = volume(effect.volumeScale)
        } else {
          player.stop()
          oneShots.removeValue(forKey: id)
        }
      }
    }


    // MARK: Short effects

    private func makeGraph() -> EffectsGraph? {
      hardwareBoundary()
      guard EffectsGraph.canConstruct() else { return nil }
      return EffectsGraph { [weak self] id in
        // AVAudioEngine posts on an internal thread. Never stop, release or wait on it here.
        self?.queue.async { [weak self] in self?.configurationChanged(id: id) }
      }
    }

    private func playEffect(_ effect: AudioEffect) -> Bool {
      if case .recovering = pool.phase { return false }
      guard let buffer = buffer(for: effect.request.asset), outputAllowed(effect.request) else { return false }
      hardwareBoundary()
      if graph == nil { graph = makeGraph() }
      guard let graph else { return false }
      if !graph.engine.isRunning {
        if pool.phase == .running || !graph.start() {
          configurationChanged(id: graph.id)
          return false
        }
        pool.phase = .running
      }
      guard outputAllowed(effect.request) else {
        if let ticket = pool.idleTicket { schedulePause(ticket) }
        return false
      }

      idleWork?.cancel()
      let voice = pool.allocate(effect)
      let lane = graph.lanes[voice.slot]
      lane.player.stop()
      lane.speed.rate = min(2, max(0.5, effect.rate))
      lane.player.volume = volume(effect.volumeScale)
      lane.player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
        self?.queue.async { [weak self] in self?.finished(voice) }
      }
      guard outputAllowed(effect.request), graph.engine.isRunning else {
        lane.player.stop()
        finished(voice)
        return false
      }
      lane.player.play()
      return true
    }

    private func finished(_ voice: AudioVoicePool.Voice) {
      if let ticket = pool.complete(voice, at: CACurrentMediaTime()) { schedulePause(ticket) }
    }

    private func schedulePause(_ ticket: AudioVoicePool.IdleTicket) {
      idleWork?.cancel()
      let work = DispatchWorkItem { [weak self] in
        guard let self, pool.phase == .running, pool.canPause(ticket, at: CACurrentMediaTime()) else { return }
        hardwareBoundary()
        graph?.engine.pause()
        pool.phase = .paused
      }
      idleWork = work
      queue.asyncAfter(deadline: .now() + 6, execute: work)
    }

    private func configurationChanged(id: UUID) {
      guard graph?.id == id else { return }
      idleWork?.cancel()
      recoveryWork?.cancel()
      let recovery = pool.configurationChanged(at: CACurrentMediaTime())
      let work = DispatchWorkItem { [weak self] in
        guard let self, graph?.id == id, pool.phase == .recovering(recovery) else { return }
        hardwareBoundary()
        graph?.stop()
        graph = nil
        if recovery.restart {
          recover(recovery, attempt: 0)
        } else {
          pool.phase = .cold
        }
      }
      recoveryWork = work
      queue.asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
    }

    private func recover(_ ticket: AudioVoicePool.Recovery, attempt: Int) {
      guard pool.phase == .recovering(ticket) else { return }
      let replacement = makeGraph()
      if let replacement, replacement.start() {
        graph = replacement
        pool.phase = .running
        if let ticket = pool.idleTicket { schedulePause(ticket) }
        return
      }
      replacement?.stop()
      // A route may briefly have no output. After bounded retries, the next cue can cold-start.
      guard attempt < 2 else { pool.phase = .cold; return }
      let retry = DispatchWorkItem { [weak self] in self?.recover(ticket, attempt: attempt + 1) }
      recoveryWork = retry
      queue.asyncAfter(deadline: .now() + .milliseconds(200 << attempt), execute: retry)
    }

    private func player(for asset: AudioAsset) -> AVAudioPlayer? {
      hardwareBoundary()
      if let bytes = cache.load(asset), let player = try? AVAudioPlayer(data: bytes) { return player }
      guard cache.policy.owns(asset) else { return nil }
      return try? AVAudioPlayer(contentsOf: asset.url)
    }

    private func playOneShot(_ effect: AudioEffect) -> Bool {
      let request = effect.request
      guard let player = player(for: request.asset) else { return false }
      player.enableRate = abs(effect.rate - 1) > 0.005
      let rate = min(2, max(0.5, effect.rate))
      if player.enableRate { player.rate = rate }
      player.volume = volume(effect.volumeScale)
      guard player.prepareToPlay(), outputAllowed(request), player.play() else { return false }
      oneShots[request.id] = (effect, player)
      queue.asyncAfter(deadline: .now() + player.duration / Double(rate) + 0.25) { [weak self] in
        self?.oneShots.removeValue(forKey: request.id)
      }
      return true
    }

    // MARK: Long tracks

    private final class DanceSession {
      let track: AudioDance
      let player: any DanceAudioPlaying
      let generation: UInt64
      var timer: DispatchSourceTimer?
      var anchor: TimeInterval = 0
      var sequence: UInt64 = 0
      var audible = false

      init(track: AudioDance, player: any DanceAudioPlaying, generation: UInt64) {
        self.track = track
        self.player = player
        self.generation = generation
      }

      func publish(playing: Bool, audioTime: TimeInterval, hostTime: TimeInterval) -> AudioClockSnapshot {
        sequence &+= 1
        let sample = AudioClockSnapshot(
          sampleSequence: sequence, performanceID: track.request.performanceID, backendGeneration: generation,
          isActuallyPlaying: playing, sampledAudioTime: audioTime, sampledHostTime: hostTime, anchorHostTime: anchor
        )
        track.clock.publish(sample)
        return sample
      }
    }

    private func valid(_ track: AudioDance) -> Bool {
      !track.clock.isCancelled && outputAllowed(track.request)
    }

    private func restoreGain(_ session: DanceSession) -> Bool {
      cache.applyGain(for: session.track, to: session.player, silent: silentDiagnostics)
    }

    private func prepare(_ track: AudioDance) -> Bool {
      guard valid(track) else { return false }
      stopDance()
      let device: (any DanceAudioPlaying)?
      if let dancePlayerFactory {
        hardwareBoundary()
        device = dancePlayerFactory(track.request.asset)
      } else {
        device = player(for: track.request.asset)
      }
      guard let player = device, valid(track) else { return false }
      player.numberOfLoops = track.looping ? -1 : 0
      // Keep a reservation silent until the queue verifies it again at the anchor. A stalled
      // driver cannot cause a cancelled reservation to start audibly behind a pending stop.
      player.volume = 0
      guard player.prepareToPlay(), valid(track) else {
        player.stop()
        return false
      }
      dance = DanceSession(track: track, player: player, generation: pool.backendGeneration)
      return true
    }

    private func schedule(_ id: UUID, target: TimeInterval?) -> AudioClockSnapshot? {
      guard let session = dance, session.track.request.id == id, session.timer == nil else { return nil }
      guard valid(session.track) else { stopDance(); return nil }
      hardwareBoundary()
      let before = hostTime()
      let deviceNow = session.player.deviceCurrentTime
      let after = hostTime()
      guard let anchor = AudioStartAnchor(before: before, deviceNow: deviceNow, after: after, target: target),
            valid(session.track), session.player.play(atTime: anchor.deviceTime), valid(session.track) else {
        stopDance()
        return nil
      }

      let afterPlay = hostTime()
      session.anchor = anchor.hostTime
      let deadline: DispatchTime
      let sample: AudioClockSnapshot
      if afterPlay < anchor.hostTime {
        guard valid(session.track) else { stopDance(); return nil }
        deadline = .now() + (anchor.hostTime - afterPlay)
        sample = session.publish(playing: false, audioTime: 0, hostTime: afterPlay)
      } else {
        // A cold HAL can return success after the anchor but never actually start.
        guard session.player.isPlaying else { stopDance(); return nil }
        let position = session.player.currentTime
        guard restoreGain(session) else { stopDance(); return nil }
        session.audible = true
        deadline = .now() + session.track.sampleInterval
        sample = session.publish(playing: true, audioTime: max(0, position), hostTime: afterPlay)
      }

      // No fallible paths between construction and activation. The serial queue
      // cannot run the handler until the activated source has been installed.
      let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
      timer.setEventHandler { [weak self] in self?.sample(id: id) }
      timer.schedule(deadline: deadline, repeating: session.track.sampleInterval, leeway: .milliseconds(1))
      timer.resume()
      session.timer = timer
      return sample
    }

    private func sample(id: UUID) {
      guard let session = dance, session.track.request.id == id else { return }
      guard valid(session.track) else { stopDance(); return }
      hardwareBoundary()
      let player = session.player
      let before = hostTime()
      let playing = player.isPlaying
      let position = player.currentTime
      let now = (before + hostTime()) / 2
      if !session.audible {
        if now < session.anchor {
          session.timer?.schedule(deadline: .now() + (session.anchor - now),
                                  repeating: session.track.sampleInterval, leeway: .milliseconds(1))
          return
        }
        guard playing, restoreGain(session) else { stopDance(); return }
        session.audible = true
      }
      _ = session.publish(playing: playing, audioTime: position, hostTime: now)
      if !playing {
        session.timer?.cancel()
        dance = nil
      }
    }

    private func stopDance() {
      guard let session = dance else { return }
      hardwareBoundary()
      session.track.clock.revoke()
      session.timer?.cancel()
      session.player.stop()
      dance = nil
    }

    func shutdown() {
      hardwareBoundary()
      idleWork?.cancel()
      recoveryWork?.cancel()
      stopDance()
      graph?.stop()
      graph = nil
      for (_, player) in oneShots.values { player.stop() }
      oneShots.removeAll()
      pcm.removeAll()
    }
  }
}

