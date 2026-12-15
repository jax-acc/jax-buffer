import AVFoundation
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

/// Multi-channel native macOS audio player driven strictly by `SettingsStore` & `PetCore`.
/// Supports named channels (e.g. `"bed"`, `"fx"`, `"foley"`, `"voice"`) plus zero-I/O preloaded
/// matte soft-clay Micro-Foley with automatic focus/silent suppression and anti-spam throttling.
@MainActor
public final class NativeAudioPlayer {
  public static let shared = NativeAudioPlayer()

  public var isEnabled: Bool = true
  public var volume: Float = 0.55
  /// Automatic contextual mute (set true during fullscreen focus protection, silent nap mode, or hidden stage).
  /// Suppresses ambient foley, plugin cues, and autonomous audio without killing an explicit user-clicked music dance.
  public var isContextSilenced: Bool = false {
    didSet {
      if isContextSilenced {
        stop(channel: "foley")
        if !currentDanceIgnoresContextSilence {
          dancePlayer?.stop()
        }
        for channel in Set(activeEntries.map(\.channel)) where channel.hasPrefix("plugin.") {
          stop(channel: channel)
        }
      }
    }
  }
  /// Hard silence when the desktop pet stage is completely hidden (stops even explicit user dances).
  public var isStageHidden: Bool = false {
    didSet {
      if isStageHidden {
        stopAll()
      }
    }
  }
  /// Intent ID of the currently running explicit user-requested music dance (bypasses silent-nap / focus context mute).
  public var explicitUserAudioIntent: String? = nil

  /// Automatically disables hardware speaker output inside XCTest runs while keeping full gating & telemetry active.
  public var suppressesHardwarePlaybackForTesting: Bool =
    ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

  public private(set) var lastPlayedFoleyCueForTesting: PetFoleyCue? = nil
  public private(set) var lastPlayedPluginAudioForTesting: (owner: String, cueKey: String)?
  public private(set) var lastDanceStartRequestForTesting: (url: URL, ignoredContextSilence: Bool)?
  public private(set) var lastDanceLoopedForTesting: Bool = false
  public private(set) var foleyPlayCountForTesting: Int = 0
  public var preloadedFoleyCueCount: Int { foleyDataCache.count }

  private struct ActiveEntry {
    let channel: String
    let player: AVAudioPlayer
  }

  private var activeEntries: [ActiveEntry] = []
  private var foleyDataCache: [PetFoleyCue: Data] = [:]
  private var pluginAudioCache: [String: [String: Data]] = [:]
  private var danceAudioDataCache: [URL: Data] = [:]
  private var oneShotAudioDataCache: [URL: Data] = [:]
  private var lastFoleyPlayedAtMs: [PetFoleyCue: Int64] = [:]
  private var pitchCursor: [PetFoleyCue: Int] = [:]

  private init() {}

  public func preloadPluginAudio(owner: String, audioMap: [String: String], baseDirectory: URL) {
    unloadPluginAudio(owner: owner)
    var sounds: [String: Data] = [:]
    for (key, path) in audioMap {
      let relativePath: String
      if path.hasPrefix("plugin://") {
        guard let asset = PackPathSecurity.parsePluginAssetURI(path), asset.moduleId == owner else { continue }
        relativePath = asset.relativePath
      } else {
        relativePath = path
      }
      guard let url = LayeredAudioAssetResolver.resolveMappedAudioURL(relativePath, inside: baseDirectory),
            let data = try? Data(contentsOf: url),
            (try? AVAudioPlayer(data: data)) != nil else { continue }
      sounds[key] = data
    }
    pluginAudioCache[owner] = sounds
  }

  public func unloadPluginAudio(owner: String) {
    stop(channel: "plugin.\(owner)")
    pluginAudioCache.removeValue(forKey: owner)
  }

  public func loadedPluginAudioCount(owner: String) -> Int {
    pluginAudioCache[owner]?.count ?? 0
  }

  @discardableResult
  public func playPluginAudio(owner: String, cueKey: String, volumeMultiplier: Float = 1.0) -> Bool {
    guard isEnabled, !isContextSilenced, volume > 0.01,
          let data = pluginAudioCache[owner]?[cueKey] else { return false }
    lastPlayedPluginAudioForTesting = (owner, cueKey)
    guard !suppressesHardwarePlaybackForTesting else { return true }
    guard let player = try? AVAudioPlayer(data: data) else { return false }
    return play(player, channel: "plugin.\(owner)", volumeScale: volumeMultiplier, rate: 1.0)
  }

  public func apply(enabled: Bool, volume: Float) {
    self.isEnabled = enabled
    self.volume = max(0, min(1, volume))
    dancePlayer?.volume = self.volume
    if !enabled || volume <= 0.01 {
      stopAll()
    }
  }

  /// Preloads all 7 tiny matte-clay WAV assets (~71 KB total) into memory for 0ms zero-I/O tactile playback.
  public func preloadFoleyAssets(baseDirectories: [URL]) {
    let fm = FileManager.default
    for cue in PetFoleyCue.allCases {
      for dir in baseDirectories {
        if let safeURL = PackPathSecurity.resolveSafeURL(relativePath: cue.relativeAssetPath, inside: dir),
           fm.fileExists(atPath: safeURL.path),
           let data = try? Data(contentsOf: safeURL),
           data.count > 44 {
          foleyDataCache[cue] = data
          break
        }
      }
    }
  }

  /// Plays one restrained matte soft-clay Micro-Foley cue if audio is enabled, not focus/silent-muted, and past per-cue throttle.
  @discardableResult
  public func playFoley(
    _ cue: PetFoleyCue,
    volumeMultiplier: Float = 1.0,
    nowMs explicitNowMs: Int64? = nil
  ) -> Bool {
    guard isEnabled, !isStageHidden, !isContextSilenced, volume > 0.01 else { return false }
    let now = explicitNowMs ?? CoreClock.nowMs()
    if let prev = lastFoleyPlayedAtMs[cue], (now - prev) < cue.minIntervalMs {
      return false
    }
    guard let data = foleyDataCache[cue] else { return false }

    lastFoleyPlayedAtMs[cue] = now
    lastPlayedFoleyCueForTesting = cue
    foleyPlayCountForTesting += 1

    guard !suppressesHardwarePlaybackForTesting else { return true }

    activeEntries.removeAll { !$0.player.isPlaying }
    // Keep at most 4 simultaneous foley voices so rapid pokes stay crisp and never muddy
    if activeEntries.filter({ $0.channel == "foley" }).count >= 4,
       let index = activeEntries.firstIndex(where: { $0.channel == "foley" }) {
      activeEntries.remove(at: index).player.stop()
    }
    guard let player = try? AVAudioPlayer(data: data) else { return false }
    let cycle = cue.pitchCycle
    let idx = pitchCursor[cue, default: 0]
    pitchCursor[cue] = (idx + 1) % max(1, cycle.count)
    let rate = cycle[idx % max(1, cycle.count)]

    player.volume = max(0, min(1, volume * cue.defaultVolumeScale * max(0.2, min(1.3, volumeMultiplier))))
    if abs(rate - 1.0) > 0.005 {
      player.enableRate = true
      player.rate = rate
    }
    player.prepareToPlay()
    player.play()
    activeEntries.append(ActiveEntry(channel: "foley", player: player))
    return true
  }

  public func resetFoleyTestingCounters() {
    lastPlayedFoleyCueForTesting = nil
    foleyPlayCountForTesting = 0
    lastFoleyPlayedAtMs.removeAll()
  }

  // The rendering view owns the player for the lifetime of its one-shot.
  private weak var dancePlayer: AVAudioPlayer?
  private var currentDanceIgnoresContextSilence: Bool = false

  /// Preloads a dance track's raw bytes off the main thread so `startDance(url:)` hits warm RAM with zero SSD stall.
  func prewarmDanceAudio(url: URL) {
    guard danceAudioDataCache[url] == nil else { return }
    Task.detached(priority: .utility) {
      guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return }
      await MainActor.run {
        let shared = NativeAudioPlayer.shared
        if shared.danceAudioDataCache.count >= 12 {
          shared.danceAudioDataCache.removeAll(keepingCapacity: true)
        }
        shared.danceAudioDataCache[url] = data
      }
    }
  }

  func startDance(url: URL, ignoreContextSilence: Bool = false, looping: Bool = false) -> AVAudioPlayer? {
    guard isEnabled, !isStageHidden, (ignoreContextSilence || !isContextSilenced), volume > 0.01 else {
      return nil
    }
    lastDanceStartRequestForTesting = (url, ignoreContextSilence)
    lastDanceLoopedForTesting = looping
    guard !suppressesHardwarePlaybackForTesting else { return nil }
    let t0 = CACurrentMediaTime()
    let wasCached = (danceAudioDataCache[url] != nil)
    let player: AVAudioPlayer?
    if let cached = danceAudioDataCache[url], let fromCache = try? AVAudioPlayer(data: cached) {
      player = fromCache
    } else if let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let fromData = try? AVAudioPlayer(data: data) {
      if danceAudioDataCache.count >= 16 {
        danceAudioDataCache.removeAll(keepingCapacity: true)
      }
      danceAudioDataCache[url] = data
      player = fromData
    } else {
      player = try? AVAudioPlayer(contentsOf: url)
    }
    guard let player else { return nil }
    dancePlayer?.stop()
    currentDanceIgnoresContextSilence = ignoreContextSilence
    player.numberOfLoops = looping ? -1 : 0
    player.volume = CommandLine.arguments.contains("--diag-performances") ? 0 : volume
    guard player.prepareToPlay(), player.play() else {
      currentDanceIgnoresContextSilence = false
      return nil
    }
    let ms = (CACurrentMediaTime() - t0) * 1000.0
    PetPerfLogger.shared.recordAudioStart(file: url.lastPathComponent, cached: wasCached, ms: ms, isDance: true)
    dancePlayer = player
    return player
  }

  public func play(url: URL?) {
    play(url: url, channel: "fx", volumeScale: 1.0, rate: 1.0)
  }

  public func play(
    url: URL?,
    channel: String = "fx",
    volumeScale: Float = 1.0,
    rate: Float = 1.0
  ) {
    guard isEnabled, !isStageHidden, !isContextSilenced, volume > 0.01, let url else { return }
    guard !suppressesHardwarePlaybackForTesting else { return }
    let t0 = CACurrentMediaTime()
    let wasCached = (oneShotAudioDataCache[url] != nil)
    let player: AVAudioPlayer?
    if let cached = oneShotAudioDataCache[url], let fromCache = try? AVAudioPlayer(data: cached) {
      player = fromCache
    } else if let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let fromData = try? AVAudioPlayer(data: data) {
      if oneShotAudioDataCache.count >= 16 {
        oneShotAudioDataCache.removeAll(keepingCapacity: true)
      }
      oneShotAudioDataCache[url] = data
      player = fromData
    } else {
      player = try? AVAudioPlayer(contentsOf: url)
    }
    guard let player else { return }
    let ok = play(player, channel: channel, volumeScale: volumeScale, rate: rate)
    if ok {
      let ms = (CACurrentMediaTime() - t0) * 1000.0
      PetPerfLogger.shared.recordAudioStart(file: url.lastPathComponent, cached: wasCached, ms: ms, isDance: false)
    }
  }

  @discardableResult
  private func play(_ player: AVAudioPlayer, channel: String, volumeScale: Float, rate: Float) -> Bool {
    activeEntries.removeAll { !$0.player.isPlaying }
    player.volume = max(0, min(1, volume * volumeScale))
    if abs(rate - 1.0) > 0.005 {
      player.enableRate = true
      player.rate = max(0.5, min(2.0, rate))
    }
    player.prepareToPlay()
    guard player.play() else { return false }
    activeEntries.append(ActiveEntry(channel: channel, player: player))
    return true
  }

  public func stop(channel: String) {
    for entry in activeEntries where entry.channel == channel {
      entry.player.stop()
    }
    activeEntries.removeAll { $0.channel == channel }
  }

  public func stopAll() {
    dancePlayer?.stop()
    currentDanceIgnoresContextSilence = false
    for entry in activeEntries {
      entry.player.stop()
    }
    activeEntries.removeAll()
  }
}
