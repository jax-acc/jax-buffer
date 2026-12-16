import CoreGraphics
import Darwin
import Foundation
import ImageIO
import os
import PetCore
import QuartzCore

/// Pure-Swift, zero-dependency, O(1) random-access Animated WebP decoder built on top of Apple `ImageIO`.
///
/// Why this exists:
/// Apple's `CGImageSourceCreateImageAtIndex` internally replays an Animated WebP from frame 0 on every
/// random/sequential index call (`O(N^2)` — ~30ms/frame on a 165-frame clip).
/// When an Animated WebP stores independent `ANMF` frames (`dispose=background` + `blend=no-blend`, or full-canvas
/// `no-blend`), each frame's `ALPH + VP8/VP8L` payload can be extracted directly from the memory-mapped RIFF
/// container and decoded in strict `O(1)` (~0.7ms/frame forward OR reverse) with bit-exact parity to `ImageIO`.
/// For third-party delta-blended Animated WebPs, it transparently falls back to `CGImageSourceCreateImageAtIndex`.
public final class AnimatedWebPClip: Sendable {
  private struct FastFrameEntry {
    let fx: Int
    let fy: Int
    let fw: Int
    let fh: Int
    let payloadRange: Range<Int>
  }

  public let url: URL
  public let frameCount: Int
  public let pixelWidth: Int
  public let pixelHeight: Int
  public let isFastRandomAccess: Bool

  private struct FileIdentity: Hashable, Sendable {
    let device: UInt64
    let inode: UInt64
    let byteCount: Int64
    let mtimeSec: Int64
    let mtimeNsec: Int64
  }

  private struct LazyMappingState: Sendable {
    var data: Data?
    var generation: UInt64 = 0
  }

  /// Direct `init?(url:)` retains `pinnedMappedData` so temporary files deleted after init remain decodable.
  /// Shared-cache instances (`retainMappedData: false`) unmap immediately after header parsing and lazily
  /// fault into a pressure-aware bounded active-mapping LRU during decoding, eliminating ~188 MiB RSS bloat.
  private let pinnedMappedData: Data?
  private let allowsLazyMapping: Bool
  private let expectedByteCount: Int
  private let indexedFileIdentity: FileIdentity?
  private let lazyMapping = OSAllocatedUnfairLock(initialState: LazyMappingState())
  private let fastFrames: [FastFrameEntry]
  private let fallbackSource: OSAllocatedUnfairLock<CGImageSource>?

  private static let sRGBColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

  private struct ActiveMappingEntry: Sendable {
    let id: ObjectIdentifier
    let generation: UInt64
    weak var clip: AnimatedWebPClip?
  }

  /// Keeps at most 4 active file-backed mmaps resident under `.normal`, 2 under `.warning`, and 0 under `.critical`
  /// (where decodes use ephemeral local mappings released immediately when the frame finishes decoding).
  private static let activeMappingLimit = 4
  private static let warningActiveMappingLimit = 2
  private static let activeMappings = OSAllocatedUnfairLock(initialState: [ActiveMappingEntry]())

  private struct ClipCacheKey: Hashable, Sendable {
    let path: String
    let identity: FileIdentity
  }

  private struct InFlightParseKey: Hashable, Sendable {
    let generation: UInt64
    let key: ClipCacheKey
  }

  private final class ParseWaiter: @unchecked Sendable {
    private let group = DispatchGroup()
    private let resultLock = OSAllocatedUnfairLock<AnimatedWebPClip?>(initialState: nil)

    init() { group.enter() }

    func finish(_ clip: AnimatedWebPClip?) {
      resultLock.withLock { $0 = clip }
      group.leave()
    }

    func wait() -> AnimatedWebPClip? {
      group.wait()
      return resultLock.withLock { $0 }
    }
  }

  private struct ClipIndexCache {
    var clearGeneration: UInt64 = 0
    var clips: [ClipCacheKey: AnimatedWebPClip] = [:]
    var inFlightParses: [InFlightParseKey: ParseWaiter] = [:]
  }

  private static let sharedClipCache = OSAllocatedUnfairLock(initialState: ClipIndexCache())
  private static let prewarmQueue = DispatchQueue(label: "top.jaxcn.jaxbuffer.webp.prewarm", qos: .utility)

  /// Optional test hook to observe actual cold header parses (used to verify R2-11 parse coalescing).
  private static let coldParseCountLock = OSAllocatedUnfairLock<Int>(initialState: 0)
  static var coldParseCountForTesting: Int { coldParseCountLock.withLock { $0 } }
  static func resetColdParseCountForTesting() { coldParseCountLock.withLock { $0 = 0 } }

  /// Test override for simulated memory pressure level (`nil` = read `SystemMemoryPressureMonitor.shared`).
  private static let pressureLevelOverride = OSAllocatedUnfairLock<Int?>(initialState: nil)
  static func setPressureLevelOverrideForTesting(_ level: Int?) {
    pressureLevelOverride.withLock { $0 = level }
  }

  private static var effectivePressureLevel: Int {
    pressureLevelOverride.withLock { $0 } ?? SystemMemoryPressureMonitor.shared.currentPressureLevel
  }

  private static func fileIdentity(at url: URL) -> FileIdentity? {
    var st = stat()
    guard stat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
    return FileIdentity(
      device: UInt64(bitPattern: Int64(st.st_dev)),
      inode: UInt64(st.st_ino),
      byteCount: Int64(st.st_size),
      mtimeSec: Int64(st.st_mtimespec.tv_sec),
      mtimeNsec: Int64(st.st_mtimespec.tv_nsec)
    )
  }

  static var clearGeneration: UInt64 { sharedClipCache.withLock { $0.clearGeneration } }

  var hasResidentLazyMappingForTesting: Bool {
    lazyMapping.withLock { $0.data != nil }
  }

  /// Drops file-backed `Data` mappings from all lazy clips in the active pool using each entry's exact
  /// registration generation so a stale eviction can never wipe a newer re-registration.
  static func releaseDormantMappings() {
    let entriesToDrop: [(AnimatedWebPClip, UInt64)] = activeMappings.withLock { list in
      let pairs = list.compactMap { entry -> (AnimatedWebPClip, UInt64)? in
        guard let clip = entry.clip else { return nil }
        return (clip, entry.generation)
      }
      list.removeAll(keepingCapacity: true)
      return pairs
    }
    for (clip, expectedGeneration) in entriesToDrop {
      clip.dropLazyMapping(ifGeneration: expectedGeneration)
    }
  }

  private func dropLazyMapping(ifGeneration expectedGeneration: UInt64?) {
    let old = lazyMapping.withLock { state -> Data? in
      if let expectedGeneration, state.generation != expectedGeneration {
        return nil
      }
      let prev = state.data
      state.data = nil
      return prev
    }
    _ = old
  }

  private func acquireMappedData() -> Data? {
    if let pinnedMappedData { return pinnedMappedData }
    guard allowsLazyMapping else { return nil }
    let pressureLevel = Self.effectivePressureLevel
    if pressureLevel < 2 {
      let existing: (Data, UInt64)? = lazyMapping.withLock { state in
        guard let data = state.data else { return nil }
        return (data, state.generation)
      }
      if let (data, gen) = existing {
        touchActiveMappingLRU(generation: gen, pressureLevel: pressureLevel)
        return data
      }
    }
    // Verify file identity (dev + ino + size + mtime) before re-mapping so an in-place asset replacement
    // (even with identical byte length!) can never be decoded through stale `fastFrames` offsets.
    if let expected = indexedFileIdentity {
      guard let current = Self.fileIdentity(at: url), current == expected else { return nil }
    }
    guard let fresh = try? Data(contentsOf: url, options: .mappedIfSafe),
          fresh.count == expectedByteCount else { return nil }
    if fresh.count >= 64 * 1024 {
      fresh.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        _ = madvise(UnsafeMutableRawPointer(mutating: base), raw.count, MADV_RANDOM)
      }
    }
    // Under `.critical` pressure, return an ephemeral local mapping that unmaps immediately when decode returns.
    if pressureLevel >= 2 {
      return fresh
    }
    let (stored, gen): (Data, UInt64) = lazyMapping.withLock { state in
      if let existing = state.data { return (existing, state.generation) }
      state.generation &+= 1
      state.data = fresh
      return (fresh, state.generation)
    }
    touchActiveMappingLRU(generation: gen, pressureLevel: pressureLevel)
    return stored
  }

  private func touchActiveMappingLRU(generation: UInt64, pressureLevel: Int) {
    let limit = pressureLevel >= 2 ? 0 : (pressureLevel == 1 ? Self.warningActiveMappingLimit : Self.activeMappingLimit)
    let myId = ObjectIdentifier(self)
    let evictedEntries: [(AnimatedWebPClip, UInt64)] = Self.activeMappings.withLock { list in
      list.removeAll { $0.clip == nil || $0.id == myId }
      if limit > 0 {
        list.append(ActiveMappingEntry(id: myId, generation: generation, clip: self))
      } else {
        return [(self, generation)]
      }
      guard list.count > limit else { return [] }
      let excessCount = list.count - limit
      let dropped = list.prefix(excessCount).compactMap { entry -> (AnimatedWebPClip, UInt64)? in
        guard let clip = entry.clip else { return nil }
        return (clip, entry.generation)
      }
      list.removeFirst(excessCount)
      return dropped
    }
    for (clip, evictedGen) in evictedEntries {
      clip.dropLazyMapping(ifGeneration: evictedGen)
    }
  }

  public static func cached(url: URL) -> AnimatedWebPClip? {
    cached(url: url, generation: clearGeneration)
  }

  /// Non-blocking index lookup only; never opens or parses a WebP file on the calling thread.
  static func cachedIfPresent(url: URL, generation: UInt64) -> AnimatedWebPClip? {
    guard generation == clearGeneration, let identity = fileIdentity(at: url) else { return nil }
    let key = ClipCacheKey(path: url.path, identity: identity)
    return sharedClipCache.withLock { $0.clearGeneration == generation ? $0.clips[key] : nil }
  }

  /// Capture the epoch before queueing, including when the caller is the catalog builder.
  /// Coalesces concurrent background cold parses for the same `(ClipCacheKey, generation)` while never
  /// blocking the main thread on background utility work.
  static func cached(url: URL, generation: UInt64) -> AnimatedWebPClip? {
    guard generation == clearGeneration, let identity = fileIdentity(at: url) else { return nil }
    let key = ClipCacheKey(path: url.path, identity: identity)
    let inFlightKey = InFlightParseKey(generation: generation, key: key)
    let isMain = Thread.isMainThread

    enum LookupOutcome {
      case hit(AnimatedWebPClip)
      case wait(ParseWaiter)
      case parse(ParseWaiter?)
      case stale
    }

    let outcome: LookupOutcome = sharedClipCache.withLock { cache in
      guard cache.clearGeneration == generation else { return .stale }
      if let hit = cache.clips[key] { return .hit(hit) }
      if !isMain {
        if let existingWaiter = cache.inFlightParses[inFlightKey] {
          return .wait(existingWaiter)
        }
        let waiter = ParseWaiter()
        cache.inFlightParses[inFlightKey] = waiter
        return .parse(waiter)
      }
      return .parse(nil)
    }

    switch outcome {
    case .stale:
      return nil
    case .hit(let clip):
      return clip
    case .wait(let waiter):
      let waited = waiter.wait()
      guard clearGeneration == generation else { return nil }
      return waited
    case .parse(let waiter):
      let t0 = CACurrentMediaTime()
      coldParseCountLock.withLock { $0 += 1 }
      let parsed = AnimatedWebPClip(url: url, retainMappedData: false, fileIdentity: identity)
      let parseMs = (CACurrentMediaTime() - t0) * 1000.0
      let result: AnimatedWebPClip? = sharedClipCache.withLock { cache in
        if let waiter, cache.inFlightParses[inFlightKey] === waiter {
          cache.inFlightParses.removeValue(forKey: inFlightKey)
        }
        guard cache.clearGeneration == generation, let parsed else { return nil }
        if let existing = cache.clips[key] { return existing }
        if cache.clips.count >= 256 { cache.clips.removeAll(keepingCapacity: true) }
        cache.clips[key] = parsed
        return parsed
      }
      waiter?.finish(result)
      if let parsed {
        PetPerfLogger.shared.recordClipOpen(
          name: url.lastPathComponent, frames: parsed.frameCount, bytes: max(0, Int(identity.byteCount)),
          fastRandomAccess: parsed.isFastRandomAccess, ms: parseMs, cacheHit: false, onMainThread: isMain
        )
      }
      return result
    }
  }

  struct PrewarmedClipEntry: Sendable {
    let name: String
    let url: URL
    let clip: AnimatedWebPClip
    let pluginModuleId: String?
    let pluginActivationID: UUID?
  }

  public static func prewarmIndexAsync(urls: [URL]) {
    guard !urls.isEmpty else { return }
    let batch = indexPrewarm(urls: urls)
    prewarmQueue.async { _ = batch() }
  }

  /// Resolves clip paths and indexes Animated WebP headers off `@MainActor` in two priority batches
  /// (core <= 5 MiB clips first, then larger performance clips only when not under memory pressure).
  /// Each clip unmaps its file immediately after header parsing (`retainMappedData: false`), keeping
  /// total resident footprint of all indexed clips to ~1–2 MiB of `FastFrameEntry` metadata.
  static func prewarmActiveFormIndexAsync(
    clipNames: [String],
    assetDirectories: [URL],
    pluginRoots: [(moduleId: String, rootDirectory: URL)],
    pluginActivations: [String: UUID],
    generation: UInt64,
    largeClipsOnly: Bool = false,
    pressureLevelProvider: @escaping @Sendable () -> Int = { AnimatedWebPClip.effectivePressureLevel },
    shouldContinue: @escaping @Sendable () -> Bool = { true },
    onBatchReady: @escaping @MainActor @Sendable (_ batchIndex: Int, [PrewarmedClipEntry]) -> Void,
    onCompleted: (@MainActor @Sendable (_ deferredLargeBatchDueToPressure: Bool) -> Void)? = nil
  ) {
    guard !clipNames.isEmpty else {
      if let onCompleted {
        DispatchQueue.main.async { onCompleted(false) }
      }
      return
    }
    prewarmQueue.async {
      guard generation == clearGeneration, shouldContinue() else { return }
      let canonicalAssetDirs = assetDirectories.map(PackPathSecurity.canonicalRootDirectory)
      let canonicalPlugins: [(moduleId: String, root: URL, prefix: String)] = pluginRoots.map { entry in
        let canonical = PackPathSecurity.canonicalRootDirectory(entry.rootDirectory)
        let prefix = canonical.path.hasSuffix("/") ? canonical.path : canonical.path + "/"
        return (moduleId: entry.moduleId, root: canonical, prefix: prefix)
      }
      let pluginById = Dictionary(uniqueKeysWithValues: canonicalPlugins.map { ($0.moduleId, $0.root) })

      struct Target {
        let name: String
        let url: URL
        let pluginModuleId: String?
        let pluginActivationID: UUID?
        let fileSize: Int
      }

      var primaryTargets: [Target] = []
      var secondaryTargets: [Target] = []
      var seenNames: Set<String> = []
      let coreThresholdBytes = 5 * 1024 * 1024

      for name in clipNames where seenNames.insert(name).inserted {
        guard generation == clearGeneration, shouldContinue() else { return }
        var resolvedURL: URL?
        var resolvedPlugin: String?
        if let parsed = PackPathSecurity.parsePluginAssetURI(name) {
          if let pluginRoot = pluginById[parsed.moduleId],
             let safeURL = PackPathSecurity.resolveRegularVisualFile(
               named: parsed.relativePath, inCanonicalDirectories: [pluginRoot]
             ) {
            resolvedURL = safeURL
            resolvedPlugin = parsed.moduleId
          }
        } else if let safeURL = PackPathSecurity.resolveRegularVisualFile(
          named: name, inCanonicalDirectories: canonicalAssetDirs
        ) {
          resolvedURL = safeURL
          resolvedPlugin = canonicalPlugins.first { safeURL.path.hasPrefix($0.prefix) }?.moduleId
        }
        guard let url = resolvedURL else { continue }
        let fileSize = Int(Self.fileIdentity(at: url)?.byteCount ?? 0)
        guard fileSize > 0 else { continue }
        let activationID = resolvedPlugin.flatMap { pluginActivations[$0] }
        if resolvedPlugin != nil && activationID == nil { continue }
        let target = Target(
          name: name, url: url, pluginModuleId: resolvedPlugin,
          pluginActivationID: activationID, fileSize: fileSize
        )
        if fileSize <= coreThresholdBytes {
          primaryTargets.append(target)
        } else {
          secondaryTargets.append(target)
        }
      }

      var deferredLargeBatch = false
      let plannedBatches: [(Int, [Target])] = largeClipsOnly
        ? [(1, secondaryTargets)]
        : [(0, primaryTargets), (1, secondaryTargets)]

      for (batchIndex, batchTargets) in plannedBatches where !batchTargets.isEmpty {
        // Defer optional large (>5 MiB) performance pre-indexing while the OS reports memory pressure.
        if batchIndex > 0 && pressureLevelProvider() > 0 {
          deferredLargeBatch = true
          break
        }
        var entries: [PrewarmedClipEntry] = []
        entries.reserveCapacity(batchTargets.count)
        for target in batchTargets {
          guard generation == clearGeneration, shouldContinue() else { return }
          if batchIndex > 0 && pressureLevelProvider() > 0 {
            deferredLargeBatch = true
            break
          }
          let maybeClip = autoreleasepool {
            cached(url: target.url, generation: generation)
          }
          if let clip = maybeClip {
            entries.append(PrewarmedClipEntry(
              name: target.name,
              url: target.url,
              clip: clip,
              pluginModuleId: target.pluginModuleId,
              pluginActivationID: target.pluginActivationID
            ))
          }
        }
        guard !entries.isEmpty, generation == clearGeneration, shouldContinue() else { continue }
        let published = entries
        DispatchQueue.main.async {
          guard generation == clearGeneration, shouldContinue() else { return }
          onBatchReady(batchIndex, published)
        }
      }

      if let onCompleted {
        let wasDeferred = deferredLargeBatch
        DispatchQueue.main.async {
          guard generation == clearGeneration, shouldContinue() else { return }
          onCompleted(wasDeferred)
        }
      }
    }
  }

  /// The generation belongs to the batch, including work still waiting in the queue.
  static func indexPrewarm(urls: [URL]) -> @Sendable () -> Int {
    let generation = clearGeneration
    return {
      var indexed = 0
      for url in Set(urls) {
        guard generation == clearGeneration else { break }
        if cached(url: url, generation: generation) != nil { indexed += 1 }
      }
      return indexed
    }
  }

  public static func clearSharedCache() {
    releaseDormantMappings()
    sharedClipCache.withLock {
      $0.clearGeneration &+= 1
      $0.clips.removeAll()
    }
  }

  public convenience init?(url: URL) {
    self.init(url: url, retainMappedData: true, fileIdentity: Self.fileIdentity(at: url))
  }

  private init?(url: URL, retainMappedData: Bool, fileIdentity: FileIdentity?) {
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else { return nil }
    self.url = url
    self.expectedByteCount = data.count
    self.indexedFileIdentity = fileIdentity ?? Self.fileIdentity(at: url)
    // Disable aggressive VM sequential read-ahead before header scanning so indexing dozens of
    // multi-MB WebPs does not fault compressed frame payloads into process RSS.
    if data.count >= 64 * 1024 {
      data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        _ = madvise(UnsafeMutableRawPointer(mutating: base), raw.count, MADV_RANDOM)
      }
    }
    // Parse and open the same bytes. A failed RIFF check must never reach ImageIO's tolerant parser.
    let container: Container
    if data.starts(with: "RIFF".utf8) || url.pathExtension.lowercased() == "webp" {
      guard let parsed = Self.parseFastIndependentWebP(data) else { return nil }
      container = parsed
    } else {
      container = .imageIO(expectedCount: nil)
    }

    switch container {
    case let .independent(width, height, entries):
      if data.count >= 64 * 1024 {
        data.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return }
          _ = madvise(UnsafeMutableRawPointer(mutating: base), raw.count, MADV_DONTNEED)
        }
      }
      // Persistent shared-cache clips drop the temporary mapping right after header indexing (`retainMappedData == false`)
      // so macOS VM unmaps the file immediately instead of retaining tens of MiB in process RSS.
      pinnedMappedData = retainMappedData ? data : nil
      allowsLazyMapping = !retainMappedData
      pixelWidth = width
      pixelHeight = height
      fastFrames = entries
      frameCount = entries.count
      isFastRandomAccess = true
      fallbackSource = nil
    case let .imageIO(expectedCount):
      guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetStatus(source) == .statusComplete else { return nil }
      let count = CGImageSourceGetCount(source)
      guard count > 0, expectedCount == nil || count == expectedCount,
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
            let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return nil }
      pinnedMappedData = nil
      allowsLazyMapping = false
      fastFrames = []
      // CGImageSource is not Sendable. After initialization it is exclusively owned by this clip's lock.
      fallbackSource = OSAllocatedUnfairLock(uncheckedState: source)
      frameCount = count
      pixelWidth = width
      pixelHeight = height
      isFastRandomAccess = false
    }
  }

  public func decodeCGImage(at index: Int) -> CGImage? {
    decodeCGImage(at: index, maxDimension: nil)
  }

  func canPatch(_ base: AnimatedWebPClip) -> Bool {
    isFastRandomAccess && frameCount == base.frameCount
      && pixelWidth == base.pixelWidth && pixelHeight == base.pixelHeight
  }

  func decodeCGImage(at index: Int, replacingRegionWith patch: AnimatedWebPClip?) -> CGImage? {
    decodeCGImage(at: index, maxDimension: nil, replacingRegionWith: patch)
  }

  public func decodeCGImage(
    at index: Int, maxDimension: Int?, replacingRegionWith patch: AnimatedWebPClip? = nil
  ) -> CGImage? {
    guard (0..<frameCount).contains(index) else { return nil }
    let longest = max(pixelWidth, pixelHeight)
    let target = min(maxDimension ?? longest, longest)
    guard target > 0 else { return nil }
    let width = max(1, (pixelWidth * target + longest / 2) / longest)
    let height = max(1, (pixelHeight * target + longest / 2) / longest)
    let variant = patch.flatMap { $0.canPatch(self) ? $0 : nil }
    let base: CGImage?
    if isFastRandomAccess {
      guard let data = acquireMappedData() else { return nil }
      base = decodeFastFrame(at: index, data: data, thumbnail: variant == nil && target < longest ? target : nil)
    } else {
      base = fallbackSource?.withLock { source in
        CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
      }
    }
    guard var image = base else { return nil }
    // Composite at the original ANMF coordinates and filter once. Rounding two scaled rectangles
    // independently shifts fingertips and creates a seam at fractional patch boundaries.
    if let variant, let data = variant.acquireMappedData() {
      image = variant.decodeFastFrame(at: index, data: data, background: image) ?? image
    }
    if image.width == width, image.height == height, Self.isNative(image) { return image }
    guard let context = Self.context(width: width, height: height) else { return nil }
    context.setBlendMode(.copy)
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }

  private static let nativeBitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

  private static func isNative(_ image: CGImage) -> Bool {
    image.bitsPerComponent == 8 && image.bitsPerPixel == 32 && image.bitmapInfo.rawValue == nativeBitmapInfo
      && image.colorSpace?.name == CGColorSpace.sRGB
  }

  private static func context(width: Int, height: Int) -> CGContext? {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
              space: sRGBColorSpace, bitmapInfo: nativeBitmapInfo)
  }

  private func decodeFastFrame(
    at index: Int, data: Data, thumbnail: Int? = nil, background: CGImage? = nil
  ) -> CGImage? {
    let f = fastFrames[index]
    guard f.payloadRange.upperBound <= data.count else { return nil }
    let slice = data[f.payloadRange]
    let hasAlpha = slice.count >= 4
      && slice[slice.startIndex] == 0x41 // 'A'
      && slice[slice.startIndex + 1] == 0x4C // 'L'
      && slice[slice.startIndex + 2] == 0x50 // 'P'
      && slice[slice.startIndex + 3] == 0x48 // 'H'

    let vp8xBytes = hasAlpha ? 18 : 0
    let riffPayloadLen = 4 + vp8xBytes + slice.count
    var out = Data(capacity: 30 + slice.count)
    out.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
    var leLen = UInt32(riffPayloadLen).littleEndian
    withUnsafeBytes(of: &leLen) { out.append(contentsOf: $0) }
    out.append(contentsOf: [0x57, 0x45, 0x42, 0x50]) // "WEBP"

    if hasAlpha {
      out.append(contentsOf: [0x56, 0x50, 0x38, 0x58]) // "VP8X"
      var sz = UInt32(10).littleEndian
      withUnsafeBytes(of: &sz) { out.append(contentsOf: $0) }
      let wm1 = f.fw - 1
      let hm1 = f.fh - 1
      out.append(contentsOf: [
        0x10, 0x00, 0x00, 0x00,
        UInt8(wm1 & 0xFF), UInt8((wm1 >> 8) & 0xFF), UInt8((wm1 >> 16) & 0xFF),
        UInt8(hm1 & 0xFF), UInt8((hm1 >> 8) & 0xFF), UInt8((hm1 >> 16) & 0xFF),
      ])
    }
    out.append(slice)

    guard let src = CGImageSourceCreateWithData(out as CFData, nil) else { return nil }
    let full = f.fx == 0 && f.fy == 0 && f.fw == pixelWidth && f.fh == pixelHeight
    if full, let thumbnail {
      let options = [
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: thumbnail,
      ] as CFDictionary
      if let small = CGImageSourceCreateThumbnailAtIndex(src, 0, options),
         max(small.width, small.height) == thumbnail { return small }
    }

    let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
    guard let subCG = CGImageSourceCreateImageAtIndex(src, 0, options),
          subCG.width == f.fw, subCG.height == f.fh else { return nil }
    if full, background == nil, Self.isNative(subCG) { return subCG }
    guard let ctx = Self.context(width: pixelWidth, height: pixelHeight) else { return nil }
    if let background {
      ctx.setBlendMode(.copy)
      ctx.draw(background, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
      ctx.setBlendMode(.normal)
    }
    // ANMF origin is top-left. Core Graphics uses the bottom-left origin.
    let dstY = pixelHeight - f.fy - f.fh
    ctx.draw(subCG, in: CGRect(x: f.fx, y: dstY, width: f.fw, height: f.fh))
    return ctx.makeImage()
  }

  private enum Container {
    case independent(width: Int, height: Int, entries: [FastFrameEntry])
    case imageIO(expectedCount: Int?)
  }

  /// nil means corrupt. A dependent frame disqualifies random access but never ends validation early.
  private static func parseFastIndependentWebP(_ data: Data) -> Container? {
    data.withUnsafeBytes { WebPReader(bytes: $0).parse() }
  }

  private struct WebPReader {
    let bytes: UnsafeRawBufferPointer

    private enum Tag: UInt32 {
      case vp8x = 0x5650_3858, anim = 0x414E_494D, anmf = 0x414E_4D46
      case alpha = 0x414C_5048, vp8 = 0x5650_3820, vp8l = 0x5650_384C
    }

    private func fourCC(_ offset: Int) -> UInt32 {
      UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }

    private func size(_ offset: Int) -> Int {
      Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
    }

    private func uint24(_ offset: Int) -> Int {
      Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8) | (Int(bytes[offset + 2]) << 16)
    }

    /// Check the header, payload AND mandatory even-byte padding against the enclosing chunk.
    private func chunk(_ cursor: inout Int, limit: Int) -> (Tag?, Range<Int>)? {
      guard limit - cursor >= 8 else { return nil }
      let tag = Tag(rawValue: fourCC(cursor))
      let length = size(cursor + 4)
      let start = cursor + 8
      guard length <= limit - start else { return nil }
      let end = start + length
      if length & 1 != 0 {
        guard end < limit, bytes[end] == 0 else { return nil }
      }
      cursor = end + (length & 1)
      return (tag, start..<end)
    }

    /// A frame contains exactly one VP8L or one optional ALPH followed by VP8.
    /// Read the bitstream dimensions without allocating or decoding a bitmap.
    private func validImage(_ payload: Range<Int>, width: Int, height: Int, nested: Bool) -> Bool {
      var cursor = payload.lowerBound
      var alpha: Range<Int>?
      var found = false
      while cursor < payload.upperBound {
        guard let (tag, range) = chunk(&cursor, limit: payload.upperBound) else { return false }
        let p = range.lowerBound
        switch tag {
        case .alpha:
          guard !found, alpha == nil, range.count > 1, bytes[p] & 0xC0 == 0,
                bytes[p] & 3 <= 1, bytes[p] & 0x30 <= 0x10 else { return false }
          alpha = range
        case .vp8, .vp8l:
          guard !found else { return false }
          let w: Int, h: Int
          if tag == .vp8 {
            guard range.count > 10, bytes[p] & 0x11 == 0x10, uint24(p + 3) == 0x2A019D else { return false }
            let partitionLength = uint24(p) >> 5
            guard partitionLength > 0, partitionLength <= range.count - 10 else { return false }
            w = (Int(bytes[p + 6]) | Int(bytes[p + 7]) << 8) & 0x3FFF
            h = (Int(bytes[p + 8]) | Int(bytes[p + 9]) << 8) & 0x3FFF
            if let alpha, bytes[alpha.lowerBound] & 3 == 0, alpha.count != 1 + w * h { return false }
          } else {
            guard alpha == nil, range.count > 5, bytes[p] == 0x2F else { return false }
            let bits = size(p + 1)
            guard bits >> 29 == 0 else { return false }
            w = 1 + (bits & 0x3FFF)
            h = 1 + ((bits >> 14) & 0x3FFF)
          }
          guard w > 0, h > 0, width == 0 || (w == width && h == height) else { return false }
          found = true
        case nil:
          // Ancillary chunks may follow the frame bitstream. The fast path needs ALPH/VP8 at its start.
          if nested && !found { return false }
        default:
          return false
        }
      }
      return found
    }

    func parse() -> Container? {
      guard bytes.count >= 12, fourCC(0) == 0x5249_4646, fourCC(8) == 0x5745_4250,
            size(4) == bytes.count - 8 else { return nil }
      var cursor = 12
      var width = 0, height = 0
      var animated = false, hasAnimationHeader = false
      var independent = true, previousDisposed = true
      var entries: [FastFrameEntry] = []
      while cursor < bytes.count {
        let start = cursor
        guard let (tag, range) = chunk(&cursor, limit: bytes.count) else { return nil }
        let p = range.lowerBound
        switch tag {
        case .vp8x:
          guard start == 12, range.count == 10, bytes[p] & 0xC1 == 0, uint24(p + 1) == 0 else { return nil }
          animated = bytes[p] & 2 != 0
          width = uint24(p + 4) + 1
          height = uint24(p + 7) + 1
          guard width * height <= UInt32.max else { return nil }
        case .anim:
          guard animated, !hasAnimationHeader, range.count == 6 else { return nil }
          hasAnimationHeader = true
        case .anmf:
          guard hasAnimationHeader, range.count > 16 else { return nil }
          let fx = 2 * uint24(p), fy = 2 * uint24(p + 3)
          let fw = 1 + uint24(p + 6), fh = 1 + uint24(p + 9)
          let flags = bytes[p + 15]
          let payload = (p + 16)..<range.upperBound
          guard flags & 0xFC == 0, fx + fw <= width, fy + fh <= height,
                payload.count <= Int(UInt32.max) - 22,
                validImage(payload, width: fw, height: fh, nested: true) else { return nil }
          let disposeBg = flags & 1 != 0
          let noBlend = flags & 2 != 0
          let full = fw == width && fh == height
          // Disposal happens *after* display. A partial frame cannot erase inherited pixels outside its rect.
          if !noBlend || (!full && (!previousDisposed || !disposeBg)) { independent = false }
          previousDisposed = disposeBg
          entries.append(FastFrameEntry(fx: fx, fy: fy, fw: fw, fh: fh, payloadRange: payload))
        case .vp8, .vp8l, .alpha:
          guard !animated, tag != .alpha || width > 0,
                validImage(start..<bytes.count, width: width, height: height, nested: false) else { return nil }
          return .imageIO(expectedCount: 1)
        case nil:
          continue
        }
      }
      guard !entries.isEmpty else { return nil }
      return independent ? .independent(width: width, height: height, entries: entries)
        : .imageIO(expectedCount: entries.count)
    }
  }
}
