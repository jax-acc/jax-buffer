import Foundation
import PetCore
import QuartzCore

/// Restrained matte soft-clay Micro-Foley cue vocabulary mapped 1:1 to physical moments.
public enum PetFoleyCue: String, CaseIterable, Sendable, Equatable {
  case poke
  case rubWarm
  case land
  case lift
  case qbeBead
  case qbeSelect
  case gasp

  public var relativeAssetPath: String {
    switch self {
    case .poke: return "audio/foley/clay_poke.wav"
    case .rubWarm: return "audio/foley/clay_rub_warm.wav"
    case .land: return "audio/foley/clay_land.wav"
    case .lift: return "audio/foley/clay_lift.wav"
    case .qbeBead: return "audio/foley/clay_qbe_bead.wav"
    case .qbeSelect: return "audio/foley/clay_qbe_select.wav"
    case .gasp: return "audio/foley/clay_gasp.wav"
    }
  }

  public var minIntervalMs: Int64 {
    switch self {
    case .poke: return 85
    case .rubWarm: return 260
    case .land: return 140
    case .lift: return 200
    case .qbeBead: return 300
    case .qbeSelect: return 120
    case .gasp: return 320
    }
  }

  public var defaultVolumeScale: Float {
    switch self {
    case .poke: return 0.62
    case .rubWarm: return 0.56
    case .land: return 0.65
    case .lift: return 0.54
    case .qbeBead: return 0.52
    case .qbeSelect: return 0.56
    case .gasp: return 0.58
    }
  }

  fileprivate var pitchCycle: [Float] {
    switch self {
    case .poke: return [0.97, 1.01, 1.04, 0.98, 1.02]
    case .rubWarm: return [0.96, 1.02, 0.99, 1.04]
    case .land: return [0.97, 1.01, 0.99]
    case .lift: return [0.98, 1.03]
    case .qbeBead, .qbeSelect: return [1.0]
    case .gasp: return [0.98, 1.02]
    }
  }
}

enum DancePreparation: Sendable {
  case ready(AudioPlaybackHandle)
  case muted, unavailable, timedOut, cancelled
}

typealias DancePreparationReply = @MainActor @Sendable (DancePreparation) -> Void

/// Main-actor audio coordinator. Only admission, identity, scheduling and observations live here.
@MainActor
public final class NativeAudioPlayer {
  public static let shared = NativeAudioPlayer(
    backend: AudioEngineBackend(),
    suppressOutput: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
      || ProcessInfo.processInfo.processName.lowercased().contains("xctest")
  )

  public var isEnabled = true {
    didSet { if oldValue != isEnabled { settingsChanged() } }
  }
  public var volume: Float = 0.55 {
    didSet { if oldValue != volume { settingsChanged() } }
  }
  public var isContextSilenced = false {
    didSet {
      guard oldValue != isContextSilenced else { return }
      policy.version &+= 1
      if isContextSilenced { policy.contextStop = policy.version }
      publishPolicy()
    }
  }
  public var isStageHidden = false {
    didSet { if oldValue != isStageHidden { settingsChanged() } }
  }
  public var explicitUserAudioIntent: String?
  public var suppressesHardwarePlaybackForTesting: Bool {
    didSet {
      guard oldValue != suppressesHardwarePlaybackForTesting else { return }
      policy.suppressOutput = suppressesHardwarePlaybackForTesting
      stopAll()
    }
  }

  public private(set) var lastPlayedFoleyCueForTesting: PetFoleyCue?
  public private(set) var lastPlayedPluginAudioForTesting: (owner: String, cueKey: String)?
  public private(set) var lastDanceStartRequestForTesting: (url: URL, ignoredContextSilence: Bool)?
  public private(set) var lastDanceLoopedForTesting = false
  public private(set) var foleyPlayCountForTesting = 0
  public var preloadedFoleyCueCount: Int { foley.count }

  private let backend: any AudioBackendControlling
  private let logger: PetPerfLogger
  private let now: @MainActor () -> TimeInterval
  typealias TimeoutScheduler = @MainActor (TimeInterval, @escaping @MainActor @Sendable () -> Void) -> Void
  private let scheduleTimeout: TimeoutScheduler
  private var policy = AudioPolicy()
  private var foley: [PetFoleyCue: AudioAsset] = [:]
  private var plugins: [String: [String: AudioAsset]] = [:]
  private var lastFoleyPlayedAtMs: [PetFoleyCue: Int64] = [:]
  private var pitchCursor: [PetFoleyCue: Int] = [:]
  private var dance: Reservation?

  init(
    backend: any AudioBackendControlling, logger: PetPerfLogger = .shared, suppressOutput: Bool = false,
    now: @escaping @MainActor () -> TimeInterval = { CACurrentMediaTime() },
    scheduleTimeout: @escaping TimeoutScheduler = { delay, action in
      DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
    }
  ) {
    self.backend = backend
    self.logger = logger
    self.now = now
    self.scheduleTimeout = scheduleTimeout
    self.suppressesHardwarePlaybackForTesting = suppressOutput
    policy.suppressOutput = suppressOutput
    backend.submit(.policy(policy))
  }

  private var audible: Bool { isEnabled && !isStageHidden && volume > 0.01 }

  public func apply(enabled: Bool, volume: Float) {
    self.isEnabled = enabled
    self.volume = max(0, min(1, volume))
  }

  private func settingsChanged() {
    policy.version &+= 1
    policy.volume = min(1, max(0, volume))
    if !audible { policy.hardStop = policy.version }
    publishPolicy()
  }

  private func publishPolicy() {
    backend.submit(.policy(policy))
    if let dance, !policy.allows(dance.track.request) {
      discard(dance, reason: audible && !isContextSilenced ? .cancelled : .muted)
    }
  }

  public func stop(channel: String) {
    policy.version &+= 1
    policy.channelStops[channel] = policy.version
    publishPolicy()
  }

  public func stopAll() {
    policy.version &+= 1
    policy.hardStop = policy.version
    policy.channelStops.removeAll(keepingCapacity: true)
    publishPolicy()
  }

  // MARK: Asset registration

  public func preloadPluginAudio(owner: String, audioMap: [String: String], baseDirectory: URL) {
    preloadPluginAudio(owner: owner, audioMap: audioMap, baseDirectory: baseDirectory, ownerActivationID: UUID())
  }

  func preloadPluginAudio(owner: String, audioMap: [String: String], baseDirectory: URL, ownerActivationID: UUID) {
    guard PackPathSecurity.isSafePluginModuleId(owner) else { return }
    unloadPluginAudio(owner: owner)
    policy.owners[owner] = ownerActivationID
    publishPolicy()
    var sounds: [String: AudioAsset] = [:]
    for (key, path) in audioMap {
      let relativePath: String
      if path.hasPrefix("plugin://") {
        guard let asset = PackPathSecurity.parsePluginAssetURI(path), asset.moduleId == owner else { continue }
        relativePath = asset.relativePath
      } else {
        relativePath = path
      }
      guard let url = LayeredAudioAssetResolver.resolveMappedAudioURL(relativePath, inside: baseDirectory) else { continue }
      sounds[key] = AudioAsset(url: url, assetRevision: policy.assetRevision, ownerActivationID: ownerActivationID)
    }
    plugins[owner] = sounds
    preload(Array(sounds.values))
  }

  public func unloadPluginAudio(owner: String) {
    plugins.removeValue(forKey: owner)
    policy.owners.removeValue(forKey: owner)
    stop(channel: "plugin.\(owner)")
  }

  func ownerActivationID(for owner: String) -> UUID? { policy.owners[owner] }

  public func loadedPluginAudioCount(owner: String) -> Int { plugins[owner]?.count ?? 0 }

  public func preloadFoleyAssets(baseDirectories: [URL]) {
    var sounds: [PetFoleyCue: AudioAsset] = [:]
    for cue in PetFoleyCue.allCases {
      for dir in baseDirectories {
        guard let url = LayeredAudioAssetResolver.resolveMappedAudioURL(cue.relativeAssetPath, inside: dir) else { continue }
        sounds[cue] = AudioAsset(url: url, assetRevision: policy.assetRevision, ownerActivationID: nil)
        break
      }
    }
    foley = sounds
    preload(Array(sounds.values))
  }

  private func preload(_ assets: [AudioAsset]) {
    // Registration is synchronous. Reads and decoding are ordered before play on the backend.
    let wav = assets.filter { $0.url.pathExtension.lowercased() == "wav" }
    backend.submit(.preload(wav) { [weak self] failed in
      guard let self, !failed.isEmpty else { return }
      self.foley = self.foley.filter { !failed.contains($0.value) }
      self.plugins = self.plugins.mapValues { $0.filter { !failed.contains($0.value) } }
    })
    for asset in assets where asset.url.pathExtension.lowercased() != "wav" { backend.submit(.prewarm(asset)) }
  }

  func invalidateAudioCaches() {
    policy.assetRevision &+= 1
    func refreshed(_ key: AudioAsset) -> AudioAsset {
      AudioAsset(url: key.url, assetRevision: policy.assetRevision, ownerActivationID: key.ownerActivationID)
    }
    foley = foley.mapValues(refreshed)
    plugins = plugins.mapValues { $0.mapValues(refreshed) }
    publishPolicy()
  }

  private func asset(for url: URL, ownerActivationID: UUID?) -> AudioAsset? {
    let owner = ownerActivationID ?? plugins.values.lazy.compactMap { map in
      map.values.first { $0.url == url }?.ownerActivationID
    }.first
    let key = AudioAsset(url: url, assetRevision: policy.assetRevision, ownerActivationID: owner)
    return policy.owns(key) ? key : nil
  }

  func prewarmDanceAudio(url: URL) {
    prewarmDanceAudio(url: url, ownerActivationID: nil)
  }

  func prewarmDanceAudio(url: URL, ownerActivationID: UUID?) {
    guard let asset = asset(for: url, ownerActivationID: ownerActivationID) else { return }
    backend.submit(.prewarm(asset))
  }

  // MARK: Effects

  @discardableResult
  public func playPluginAudio(owner: String, cueKey: String, volumeMultiplier: Float = 1) -> Bool {
    guard isEnabled, volume > 0.01, !isContextSilenced, let asset = plugins[owner]?[cueKey] else { return false }
    // A plugin can register a cue before the stage becomes visible. The Bool reports admission.
    lastPlayedPluginAudioForTesting = (owner, cueKey)
    if !isStageHidden { playEffect(asset, channel: "plugin.\(owner)", volumeScale: volumeMultiplier, rate: 1) }
    return true
  }

  @discardableResult
  public func playFoley(_ cue: PetFoleyCue, volumeMultiplier: Float = 1, nowMs explicitNowMs: Int64? = nil) -> Bool {
    guard audible, !isContextSilenced, let asset = foley[cue] else { return false }
    let now = explicitNowMs ?? CoreClock.nowMs()
    if let previous = lastFoleyPlayedAtMs[cue], now - previous < cue.minIntervalMs { return false }
    lastFoleyPlayedAtMs[cue] = now
    lastPlayedFoleyCueForTesting = cue
    foleyPlayCountForTesting += 1
    let cycle = cue.pitchCycle
    let index = pitchCursor[cue, default: 0]
    pitchCursor[cue] = (index + 1) % cycle.count
    playEffect(asset, channel: "foley", volumeScale: cue.defaultVolumeScale * max(0.2, min(1.3, volumeMultiplier)),
               rate: cycle[index])
    return true
  }

  public func resetFoleyTestingCounters() {
    lastPlayedFoleyCueForTesting = nil
    foleyPlayCountForTesting = 0
    lastFoleyPlayedAtMs.removeAll()
  }

  public func play(url: URL?) {
    play(url: url, channel: "fx", volumeScale: 1, rate: 1)
  }

  public func play(url: URL?, channel: String = "fx", volumeScale: Float = 1, rate: Float = 1) {
    guard audible, !isContextSilenced, let url, let asset = asset(for: url, ownerActivationID: nil) else { return }
    playEffect(asset, channel: channel, volumeScale: volumeScale, rate: rate)
  }

  private func playEffect(_ asset: AudioAsset, channel: String, volumeScale: Float, rate: Float) {
    let request = AudioRequest(performanceID: UUID(), policyVersion: policy.version, asset: asset,
                               channel: channel, ignoreContextSilence: false)
    let effect = AudioEffect(request: request, volumeScale: volumeScale, rate: rate)
    dispatch(request, isDance: false, command: { .play(effect, $0) }) { [weak self] _ in
      self?.policy.allows(request) == true
    }
  }


  // MARK: Preparation and the common host-time barrier

  @MainActor
  private final class Reservation {
    let track: AudioDance
    let handle: AudioPlaybackHandle
    let deadline: TimeInterval
    var preparation: DancePreparationReply?
    var start: AudioStartReply?
    var scheduled = false

    init(track: AudioDance, handle: AudioPlaybackHandle, deadline: TimeInterval, reply: @escaping DancePreparationReply) {
      self.track = track
      self.handle = handle
      self.deadline = deadline
      self.preparation = reply
    }
  }

  /// Prepare concurrently with image decoding. A ready result owns no audible reservation yet.
  /// The caller releases the barrier exactly once via scheduleDance after its image is ready.
  @discardableResult
  func prepareDanceAsync(
    url: URL, performanceID: UUID, ignoreContextSilence: Bool = false, looping: Bool = false,
    diagnosticHighRateSampling: Bool = false, completion: @escaping DancePreparationReply
  ) -> AudioPlaybackHandle? {
    prepareDanceAsync(
      url: url, performanceID: performanceID, ignoreContextSilence: ignoreContextSilence, looping: looping,
      diagnosticHighRateSampling: diagnosticHighRateSampling, ownerActivationID: nil, completion: completion
    )
  }

  @discardableResult
  func prepareDanceAsync(
    url: URL, performanceID: UUID, ignoreContextSilence: Bool = false, looping: Bool = false,
    diagnosticHighRateSampling: Bool = false, ownerActivationID: UUID?,
    completion: @escaping DancePreparationReply
  ) -> AudioPlaybackHandle? {
    guard audible, ignoreContextSilence || !isContextSilenced else {
      completion(.muted)
      return nil
    }
    guard let asset = asset(for: url, ownerActivationID: ownerActivationID) else {
      completion(.cancelled)
      return nil
    }
    if let dance { discard(dance, reason: .cancelled) }
    lastDanceStartRequestForTesting = (url, ignoreContextSilence)
    lastDanceLoopedForTesting = looping

    let request = AudioRequest(performanceID: performanceID, policyVersion: policy.version, asset: asset,
                               channel: "dance", ignoreContextSilence: ignoreContextSilence)
    let highRate = diagnosticHighRateSampling || CommandLine.arguments.contains("--diag-performances")
    let track = AudioDance(request: request, clock: AudioClockMailbox(), looping: looping,
                           diagnosticHighRateSampling: highRate)
    let id = request.id
    let handle = AudioPlaybackHandle(id: id, clock: track.clock) { [weak self, backend] in
      backend.submit(.cancel(id))
      Task { @MainActor [weak self] in
        guard let self, let current = self.dance, current.handle.id == id else { return }
        self.discard(current, reason: .cancelled)
      }
    }
    let timeout = Double(PlaybackSessionStateMachine.audioTimeoutMs) / 1000
    dance = Reservation(track: track, handle: handle, deadline: now() + timeout, reply: completion)
    scheduleTimeout(timeout) { [weak self] in
      _ = self?.resolve(id, result: nil)
    }
    dispatch(request, isDance: true, command: { .prepare(track, $0) }) { [weak self] result in
      self?.resolve(id, result: result) == true
    }
    return handle
  }

  /// One actor-isolated slot arbitrates both events. A delayed timer cannot let 181 ms win.
  private func resolve(_ id: UUID, result: AudioBackendResult?) -> Bool {
    guard let current = dance, current.handle.id == id, let reply = current.preparation else { return false }
    let instant = now()
    if result == nil && instant < current.deadline { return false }
    current.preparation = nil
    let decision: DancePreparation
    if current.track.clock.isCancelled || !policy.allows(current.track.request) {
      decision = .cancelled
    } else if result == nil || instant > current.deadline {
      decision = .timedOut
    } else if result?.succeeded == true {
      reply(.ready(current.handle))
      return true
    } else {
      decision = .unavailable
    }
    dance = nil
    current.handle.cancel()
    reply(decision)
    return false
  }

  func scheduleDance(
    _ handle: AudioPlaybackHandle, atHostTime target: TimeInterval? = nil,
    completion: @escaping AudioStartReply
  ) {
    guard let current = dance, current.handle.id == handle.id, current.preparation == nil,
          !current.scheduled, !current.track.clock.isCancelled, policy.allows(current.track.request) else {
      completion(nil)
      return
    }
    current.scheduled = true
    current.start = completion
    let id = handle.id
    backend.submit(.schedule(id, atHostTime: target) { [weak self] snapshot in
      guard let self, let current = self.dance, current.handle.id == id, let reply = current.start else { return }
      current.start = nil
      guard let snapshot, snapshot.performanceID == current.track.request.performanceID,
            self.policy.allows(current.track.request), !current.track.clock.isCancelled else {
        self.discard(current, reason: .unavailable)
        reply(nil)
        return
      }
      reply(snapshot)
    })
  }

  private func discard(_ current: Reservation, reason: DancePreparation) {
    dance = nil
    current.handle.cancel()
    let preparation = current.preparation
    let start = current.start
    current.preparation = nil
    current.start = nil
    // The caller may immediately submit another performance. Finish the policy transaction first.
    if preparation != nil || start != nil {
      DispatchQueue.main.async {
        preparation?(reason)
        start?(nil)
      }
    }
  }

  @discardableResult
  func prepareAndStartDanceHandle(
    url: URL, performanceID: UUID, ignoreContextSilence: Bool = false, looping: Bool = false,
    diagnosticHighRateSampling: Bool = false, ownerActivationID: UUID? = nil,
    completion: @escaping AudioStartReply = { _ in }
  ) -> AudioPlaybackHandle? {
    prepareDanceAsync(
      url: url, performanceID: performanceID, ignoreContextSilence: ignoreContextSilence, looping: looping,
      diagnosticHighRateSampling: diagnosticHighRateSampling, ownerActivationID: ownerActivationID
    ) { [weak self] decision in
      guard let self, case .ready(let handle) = decision else { completion(nil); return }
      self.scheduleDance(handle, completion: completion)
    }
  }

  func startDance(url: URL, ignoreContextSilence: Bool = false, looping: Bool = false) -> AudioPlaybackHandle? {
    prepareAndStartDanceHandle(url: url, performanceID: UUID(), ignoreContextSilence: ignoreContextSilence, looping: looping)
      .map(AudioPlaybackHandle.init(holdingFirstFrameOf:))
  }

  // MARK: Telemetry

  @MainActor
  private final class DispatchTiming {
    let created = CACurrentMediaTime()
    var enqueued: TimeInterval = 0
    var returned: TimeInterval = 0
  }

  private func dispatch(
    _ request: AudioRequest, isDance: Bool,
    command: (@escaping AudioBackendReply) -> AudioBackendCommand,
    apply: @escaping @MainActor @Sendable (AudioBackendResult) -> Bool
  ) {
    let timing = DispatchTiming()
    let message = command { [logger] result in
      let received = CACurrentMediaTime()
      let applied = apply(result)
      let finished = CACurrentMediaTime()
      logger.recordAudioDispatch(
        file: request.asset.url.lastPathComponent, channel: request.channel, isDance: isDance,
        mainDispatchMs: (timing.returned - timing.created) * 1000,
        backendPrepareMs: (result.completed - result.started) * 1000,
        cached: result.cached, succeeded: result.succeeded && applied
      )
      logger.recordAsyncStageTimestamps(
        kind: isDance ? "audio.prepare" : "audio.play", id: request.id,
        requestCreated: timing.created, queueEnqueued: timing.enqueued, executionStarted: result.started,
        completed: result.completed, mainReceived: received, applied: finished, discarded: !applied
      )
    }
    timing.enqueued = CACurrentMediaTime()
    backend.submit(message)
    timing.returned = CACurrentMediaTime()
  }
}
