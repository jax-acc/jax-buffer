import QuartzCore
import Cocoa
import ImageIO
import os
import PetCore

/// Owns mask jobs, hit regions and cursor invalidation. Only geometry for the current sprite may be published.
@MainActor
final class PetHitTestGeometry {
  private unowned let stageView: LayeredPetView

  init(stageView: LayeredPetView) { self.stageView = stageView }

  func clearCursor(force: Bool = false) {
    if force || (lastCursorVisualState != nil && lastCursorVisualState != .arrow) {
      NSCursor.arrow.set()
    }
    lastCursorVisualState = nil
  }

  func beginGrab() {
    lastCursorVisualState = .grab
    activeGrabCursor.set()
    stageView.window?.invalidateCursorRects(for: stageView)
  }

  func beginTick() {
    currentTickSilhouetteMs = 0
    currentTickCursorMs = 0
  }

  func cancelRasterization() { silhouetteJob = nil }

  func clearAssetCache() {
    cancelRasterization()
    silhouetteCache.removeAllObjects()
    cachedActiveSilhouetteCG = nil
    cachedActiveSilhouette = nil
    cachedActiveSilhouetteContext = nil
    customTouchCursor = nil
    customGrabCursor = nil
    lastCursorOverrideSig = ""
  }

  private var customTouchCursor: NSCursor?
  private var customGrabCursor: NSCursor?
  private var lastCursorOverrideSig: String = ""

  enum CursorVisualState: Equatable {
    case arrow
    case quickAdd
    case grab
    case customTouch
    case zone(PetBodyZone, Bool)
  }
  private var customTrackingAreas: [NSTrackingArea] = []
  private var lastSilhouetteTrackingRect: CGRect = .zero
  private var lastSilhouetteCursorBandSignature: String = ""
  private var lastSilhouetteRefreshWallTime: CFTimeInterval = 0
  private var lastSilhouetteRefreshIntent: String = ""
  private var lastCursorVisualState: CursorVisualState? = nil
  private struct SilhouetteClipContext: Equatable {
    let poseRevision: UInt64
    let mountGeneration: UInt64
    let clipIdentity: String
    let viewBounds: CGRect
    let builtAt: CFTimeInterval
  }

  private struct DedicatedSilhouetteScheduler: FrameDecodeScheduling {
    static let shared = Self()
    private static let queue = DispatchQueue(
      label: "top.jaxcn.jaxbuffer.silhouette",
      qos: .userInitiated,
      autoreleaseFrequency: .workItem
    )

    func schedule(priority: FrameDecodePriority, _ work: @escaping @Sendable () -> Void) {
      Self.queue.async(execute: work)
    }
  }

  private var cachedActiveSilhouetteCG: CGImage? = nil
  private var cachedActiveSilhouette: SpriteAlphaSilhouette? = nil
  private var cachedActiveSilhouetteContext: SilhouetteClipContext? = nil
  private var lastOffscreenSample: CFTimeInterval = 0
  private(set) var currentTickSilhouetteMs: Double = 0
  private(set) var currentTickCursorMs: Double = 0
  private final class CachedMask {
    weak var image: CGImage?
    let mask: SpriteAlphaSilhouette
    init(_ image: CGImage, _ mask: SpriteAlphaSilhouette) {
      self.image = image
      self.mask = mask
    }
  }

  private let silhouetteCache: NSCache<NSString, CachedMask> = {
    let cache = NSCache<NSString, CachedMask>()
    cache.countLimit = 160
    cache.totalCostLimit = 12 * 1024 * 1024
    return cache
  }()
  private var silhouetteJob: UUID?
  var silhouetteScheduler: any FrameDecodeScheduling = DedicatedSilhouetteScheduler.shared {
    didSet { silhouetteJob = nil }
  }

  /// Applies optional pack-declared custom hover/grab cursors (`FormVisualOverrides`),
  /// seamlessly falling back to the standard macOS cursors when unset or missing.
  func updateVisualOverrides(_ overrides: FormVisualOverrides?, baseDirectories: [URL]) {
    let sig = "\(overrides?.touchCursor?.asset ?? "")|\(overrides?.grabCursor?.asset ?? "")|\(baseDirectories.map(\.path).joined(separator: ","))"
    guard sig != lastCursorOverrideSig else { return }
    lastCursorOverrideSig = sig
    customTouchCursor = nil
    customGrabCursor = nil
    for (touch, spec) in [(true, overrides?.touchCursor), (false, overrides?.grabCursor)] {
      guard let spec else { continue }
      stageView.playback.loadStill(spec.asset, directories: baseDirectories, priority: .nextSegment) { [weak self] cg in
        guard let self, lastCursorOverrideSig == sig else { return }
        let cursor = buildCustomCursor(spec: spec, raw: stageView.playback.sprite(cg))
        if touch { customTouchCursor = cursor } else { customGrabCursor = cursor }
        stageView.window?.invalidateCursorRects(for: stageView)
      }
    }
    stageView.window?.invalidateCursorRects(for: stageView)
  }

  private func buildCustomCursor(spec: CustomCursorSpec, raw: NSImage) -> NSCursor? {
    let dim = CGFloat(spec.pointSize)
    let scaled = NSImage(size: NSSize(width: dim, height: dim))
    scaled.lockFocus()
    raw.draw(in: NSRect(x: 0, y: 0, width: dim, height: dim), from: .zero, operation: .sourceOver, fraction: 1.0)
    scaled.unlockFocus()
    let hotSpot = NSPoint(x: dim * CGFloat(spec.hotSpotX), y: dim * CGFloat(spec.hotSpotY))
    return NSCursor(image: scaled, hotSpot: hotSpot)
  }

  private var activeTouchCursor: NSCursor { customTouchCursor ?? PetCursorKit.petHeadCursor }
  private var activeGrabCursor: NSCursor { customGrabCursor ?? PetCursorKit.grabHoldCursor }

  /// A mask belongs to the exact image that was presented.
  private final class SpriteAlphaSilhouette: Sendable {
    static let hitAlphaThreshold: UInt8 = 24
    static let maxMaskDim: Int = 192

    let width: Int
    let height: Int
    let alphaBytes: [UInt8]
    /// Bottom-up normalized opaque bounding box (`u ∈ [0,1]`, `v ∈ [0,1]`).
    let normalizedOpaqueBounds: CGRect
    /// Up to 10 horizontal scanline strips in bottom-up normalized sprite coordinates hugging opaque pixels.
    let normalizedCursorBands: [CGRect]

    init?(cgImage: CGImage) {
      let srcW = max(1, cgImage.width)
      let srcH = max(1, cgImage.height)
      let maxSide = max(srcW, srcH)
      let scale = min(1.0, Double(Self.maxMaskDim) / Double(maxSide))
      let w = max(1, Int(round(Double(srcW) * scale)))
      let h = max(1, Int(round(Double(srcH) * scale)))

      var rgba = [UInt8](repeating: 0, count: w * h * 4)
      let drew: Bool = rgba.withUnsafeMutableBytes { rawBuf in
        guard let basePtr = rawBuf.baseAddress,
              let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: basePtr,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
          return false
        }
        ctx.interpolationQuality = .none
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
      }
      guard drew else { return nil }

      var bytes = [UInt8](repeating: 0, count: w * h)
      var minX = w
      var maxX = -1
      var minRow = h
      var maxRow = -1
      let threshold = Self.hitAlphaThreshold
      rgba.withUnsafeBufferPointer { rgbaBuf in
        bytes.withUnsafeMutableBufferPointer { alphaBuf in
          guard let src = rgbaBuf.baseAddress, let dst = alphaBuf.baseAddress else { return }
          for row in 0..<h {
            let rowOffset = row * w
            for col in 0..<w {
              let idx = rowOffset + col
              let a = src[(idx << 2) + 3]
              dst[idx] = a
              if a >= threshold {
                if col < minX { minX = col }
                if col > maxX { maxX = col }
                if row < minRow { minRow = row }
                if row > maxRow { maxRow = row }
              }
            }
          }
        }
      }

      self.width = w
      self.height = h
      self.alphaBytes = bytes

      if maxX >= minX && maxRow >= minRow {
        let wf = CGFloat(w)
        let hf = CGFloat(h)
        let u0 = CGFloat(minX) / wf
        let u1 = CGFloat(maxX + 1) / wf
        let v0 = 1.0 - CGFloat(maxRow + 1) / hf
        let v1 = 1.0 - CGFloat(minRow) / hf
        self.normalizedOpaqueBounds = CGRect(x: u0, y: v0, width: max(0, u1 - u0), height: max(0, v1 - v0))

        let spanRows = max(1, maxRow - minRow + 1)
        let bandCount = min(10, spanRows)
        var bands: [CGRect] = []
        bands.reserveCapacity(bandCount)
        for b in 0..<bandCount {
          let r0 = minRow + (b * spanRows) / bandCount
          let r1 = min(maxRow, minRow + ((b + 1) * spanRows) / bandCount - 1)
          guard r1 >= r0 else { continue }
          var bMinX = w
          var bMaxX = -1
          for row in r0...r1 {
            let rowOffset = row * w
            for col in 0..<w where bytes[rowOffset + col] >= Self.hitAlphaThreshold {
              if col < bMinX { bMinX = col }
              if col > bMaxX { bMaxX = col }
            }
          }
          if bMaxX >= bMinX {
            let bu0 = CGFloat(bMinX) / wf
            let bu1 = CGFloat(bMaxX + 1) / wf
            let bv0 = 1.0 - CGFloat(r1 + 1) / hf
            let bv1 = 1.0 - CGFloat(r0) / hf
            bands.append(CGRect(x: bu0, y: bv0, width: max(0, bu1 - bu0), height: max(0, bv1 - bv0)))
          }
        }
        self.normalizedCursorBands = bands
      } else {
        self.normalizedOpaqueBounds = .zero
        self.normalizedCursorBands = []
      }
    }

    func containsOpaque(u: CGFloat, v: CGFloat) -> Bool {
      guard u >= 0, u < 1, v > 0, v <= 1 else { return false }
      let x = Int(u * CGFloat(width))
      let y = Int((1 - v) * CGFloat(height))
      return y < height && alphaBytes[y * width + x] >= Self.hitAlphaThreshold
    }
  }

  struct SpriteHitPlacement {
    let cgImage: CGImage
    let frameKey: String
    let spriteBounds: CGRect
    let anchorPoint: CGPoint
    let position: CGPoint
    let scaleX: CGFloat
    let scaleY: CGFloat
    let rotation: CGFloat
  }

  /// Non-nil only for an active multi-frame clip (or jump clip override) so a committed
  /// silhouette remains usable across consecutive 60fps frames of the exact same clip while
  /// static/living plates, pose changes, resizes, remounts and cache clears stay strictly exact.
  private func activeMultiFrameClipIdentity() -> String? {
    if stageView.sprites.jumpOverrideImage != nil && stageView.sprites.jumpOverrideCGImage != nil {
      guard let path = stageView.sprites.jumpOverrideClipPath, !path.isEmpty else { return nil }
      return "jump|\(path)"
    }
    guard let seg = stageView.playback.activeSegment, seg.count > 1 else { return nil }
    switch seg.source {
    case .animatedClip(let path, _, let reversed):
      return "clip|\(seg.label)|\(path)|\(reversed ? 1 : 0)"
    case .paths(let list):
      return "paths|\(seg.label)|\(list.first ?? "")|\(list.count)"
    }
  }

  private func matchingActiveClipSilhouette(clipIdentity: String?) -> (mask: SpriteAlphaSilhouette, builtAt: CFTimeInterval)? {
    guard let clipIdentity,
          let mask = cachedActiveSilhouette,
          let ctx = cachedActiveSilhouetteContext,
          ctx.clipIdentity == clipIdentity,
          ctx.poseRevision == stageView.playback.posePlaybackRevision,
          ctx.mountGeneration == stageView.playback.mountGeneration,
          abs(ctx.viewBounds.width - stageView.bounds.width) < 0.5,
          abs(ctx.viewBounds.height - stageView.bounds.height) < 0.5 else {
      return nil
    }
    return (mask, ctx.builtAt)
  }

  private func hasUsableSilhouette(for placement: SpriteHitPlacement) -> Bool {
    if cachedActiveSilhouetteCG === placement.cgImage && cachedActiveSilhouette != nil {
      return true
    }
    return matchingActiveClipSilhouette(clipIdentity: activeMultiFrameClipIdentity()) != nil
  }

  private func resolveSpriteSilhouette(
    for cgImage: CGImage, frameKey: String, forHit: Bool = false
  ) -> SpriteAlphaSilhouette? {
    let clipIdentity = activeMultiFrameClipIdentity()
    if let cachedCG = cachedActiveSilhouetteCG, cachedCG === cgImage, let cached = cachedActiveSilhouette {
      return cached
    }
    let variant = stageView.playback.playbackIdentity?.variantIdentity ?? ""
    let owner = stageView.playback.playbackIdentity?.ownerActivationID?.uuidString ?? ""
    let cacheKeyStr = frameKey.isEmpty ? nil : "\(frameKey)|\(cgImage.width)x\(cgImage.height)|\(owner)|\(variant)"
    if let cacheKeyStr, let cached = silhouetteCache.object(forKey: cacheKeyStr as NSString),
       cached.image === cgImage {
      cachedActiveSilhouetteCG = cgImage
      cachedActiveSilhouette = cached.mask
      cachedActiveSilhouetteContext = clipIdentity.map {
        SilhouetteClipContext(
          poseRevision: stageView.playback.posePlaybackRevision,
          mountGeneration: stageView.playback.mountGeneration,
          clipIdentity: $0,
          viewBounds: stageView.bounds,
          builtAt: CACurrentMediaTime()
        )
      }
      return cached.mask
    }

    let activeClipFallback = matchingActiveClipSilhouette(clipIdentity: clipIdentity)
    let now = CACurrentMediaTime()
    if silhouetteJob == nil {
      let shouldThrottle: Bool
      if let activeClipFallback {
        // Keep silhouette refreshed at ~10Hz during 60fps playback without thrashing or starving clicks.
        shouldThrottle = (now - activeClipFallback.builtAt) < 0.10
      } else if !forHit, stageView.window == nil, (stageView.playback.activeSegment?.count ?? 0) > 1 {
        shouldThrottle = (now - lastOffscreenSample) < 0.10
      } else {
        shouldThrottle = false
      }
      if !shouldThrottle {
        if !forHit && stageView.window == nil { lastOffscreenSample = now }
        let job = UUID()
        let revision = stageView.playback.posePlaybackRevision
        let mount = stageView.playback.mountGeneration
        let capturedBounds = stageView.bounds
        silhouetteJob = job
        let limit = silhouetteCache.countLimit
        silhouetteScheduler.schedule(priority: .nextSegment) { [weak self] in
          let start = CACurrentMediaTime()
          let mask = SpriteAlphaSilhouette(cgImage: cgImage)
          let cost = (CACurrentMediaTime() - start) * 1000
          PetPerfLogger.shared.recordSilhouetteBuild(
            frameKey: frameKey, ms: cost,
            dim: SpriteAlphaSilhouette.maxMaskDim, cacheSize: limit, onMainThread: Thread.isMainThread
          )
          DispatchQueue.main.async { [weak self] in
            guard let self, silhouetteJob == job else { PetPerfLogger.shared.recordSilhouetteDiscard(); return }
            silhouetteJob = nil
            guard revision == stageView.playback.posePlaybackRevision,
                  mount == stageView.playback.mountGeneration,
                  let mask,
                  let live = currentSpriteHitPlacement() else {
              PetPerfLogger.shared.recordSilhouetteDiscard()
              return
            }
            let exactMatch = (live.cgImage === cgImage && live.frameKey == frameKey)
            let sameActiveClip = clipIdentity != nil
              && clipIdentity == activeMultiFrameClipIdentity()
              && abs(capturedBounds.width - stageView.bounds.width) < 0.5
              && abs(capturedBounds.height - stageView.bounds.height) < 0.5
            guard exactMatch || sameActiveClip else {
              PetPerfLogger.shared.recordSilhouetteDiscard()
              return
            }
            if let cacheKeyStr {
              silhouetteCache.setObject(CachedMask(cgImage, mask), forKey: cacheKeyStr as NSString, cost: mask.alphaBytes.count)
            }
            cachedActiveSilhouetteCG = cgImage
            cachedActiveSilhouette = mask
            cachedActiveSilhouetteContext = clipIdentity.map {
              SilhouetteClipContext(
                poseRevision: revision,
                mountGeneration: mount,
                clipIdentity: $0,
                viewBounds: stageView.bounds,
                builtAt: CACurrentMediaTime()
              )
            }
            stageView.refreshSilhouetteTrackingAndCursorRectsIfNeeded()
          }
        }
      }
    }
    return activeClipFallback?.mask
  }

  func currentSpriteHitPlacement() -> SpriteHitPlacement? {
    guard stageView.bounds.width > 1, stageView.bounds.height > 1 else { return nil }
    if stageView.sprites.isUsingGPULayerPath,
       let cg = stageView.sprites.lastRenderedGPUCGImage,
       stageView.sprites.lastRenderedGPUBounds.width > 1,
       stageView.sprites.lastRenderedGPUBounds.height > 1,
       abs(stageView.sprites.lastRenderedGPUViewBounds.width - stageView.bounds.width) < 0.5,
       abs(stageView.sprites.lastRenderedGPUViewBounds.height - stageView.bounds.height) < 0.5 {
      return SpriteHitPlacement(
        cgImage: cg,
        frameKey: stageView.sprites.lastRenderedGPUFrameKey,
        spriteBounds: stageView.sprites.lastRenderedGPUBounds,
        anchorPoint: stageView.sprites.lastRenderedGPUAnchorPoint,
        position: stageView.sprites.lastRenderedGPUPosition,
        scaleX: stageView.sprites.lastRenderedGPUScaleX,
        scaleY: stageView.sprites.lastRenderedGPUScaleY,
        rotation: stageView.sprites.lastRenderedGPURotation
      )
    }
    // A GPU panel with no committed frame (including a resize) is transparent.
    guard !stageView.sprites.isUsingGPULayerPath else { return nil }
    let hasJumpOverride = (stageView.sprites.jumpOverrideImage != nil && stageView.sprites.jumpOverrideCGImage != nil)
    let living = hasJumpOverride ? nil : stageView.sprites.resolveActiveLivingVisual()
    guard let img = stageView.sprites.jumpOverrideImage ?? living?.image ?? stageView.sprites.baseImage,
          let cg = stageView.sprites.jumpOverrideCGImage ?? living?.cgImage ?? stageView.sprites.baseCGImage ?? img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return nil
    }
    let toRig = hasJumpOverride ? nil : stageView.sprites.resolvedPoseRigCached(forAsset: stageView.sprites.baseImageName)
    let toGeom = stageView.computeCanonicalSpriteGeometry(for: img, rig: toRig)
    guard toGeom.width > 1, toGeom.height > 1 else { return nil }

    let canonicalH = stageView.bounds.height * stageView.renderedHeightRatio
    let groundY = stageView.bounds.midY - canonicalH * 0.5 + stageView.baseVerticalOffset
    let visualLifted = stageView.playback.isLiftedVisualPose
    let anchorYNormalized: CGFloat
    let anchorPosY: CGFloat
    let rotation: CGFloat
    if visualLifted || abs(stageView.sprites.pendulumAngle) > 0.002 {
      let pivotLocalY = canonicalH * 0.88
      anchorYNormalized = (pivotLocalY + toGeom.baselineLift) / max(1.0, toGeom.height)
      anchorPosY = groundY + stageView.sprites.hopLiftOffset + pivotLocalY
      rotation = stageView.sprites.pendulumAngle
    } else {
      anchorYNormalized = toGeom.baselineLift / max(1.0, toGeom.height)
      anchorPosY = groundY + stageView.sprites.hopLiftOffset
      rotation = stageView.sprites.jumpTiltRad
    }
    let frameKey: String
    if hasJumpOverride {
      frameKey = "jump|\(stageView.sprites.jumpOverrideClipPath ?? "")#\(stageView.sprites.jumpOverrideFrameIndex)"
    } else if let living {
      frameKey = "living|\(living.assetPath)"
    } else if let seg = stageView.playback.activeSegment {
      frameKey = "seg|\(seg.cacheKey(at: stageView.playback.currentFrameIndex))"
    } else {
      frameKey = "base|\(stageView.sprites.baseImageName)"
    }
    return SpriteHitPlacement(
      cgImage: cg,
      frameKey: frameKey,
      spriteBounds: CGRect(x: 0, y: 0, width: toGeom.width, height: toGeom.height),
      anchorPoint: CGPoint(x: 0.5, y: anchorYNormalized),
      position: CGPoint(x: stageView.bounds.midX, y: anchorPosY),
      scaleX: stageView.sprites.mirrorSign,
      scaleY: 1.0,
      rotation: rotation
    )
  }

  private func spriteLocalUV(for localPoint: NSPoint, placement: SpriteHitPlacement) -> (u: CGFloat, v: CGFloat)? {
    let w = placement.spriteBounds.width
    let h = placement.spriteBounds.height
    guard w > 1, h > 1, abs(placement.scaleX) > 0.01, abs(placement.scaleY) > 0.01 else { return nil }
    let tx = localPoint.x - placement.position.x
    let ty = localPoint.y - placement.position.y
    let rx: CGFloat
    let ry: CGFloat
    if abs(placement.rotation) > 0.0005 {
      let c = cos(placement.rotation)
      let s = sin(placement.rotation)
      rx = tx * c + ty * s
      ry = -tx * s + ty * c
    } else {
      rx = tx
      ry = ty
    }
    let lx = rx / placement.scaleX + placement.anchorPoint.x * w
    let ly = ry / placement.scaleY + placement.anchorPoint.y * h
    return (lx / w, ly / h)
  }

  private func viewRect(forNormalizedSpriteRect normRect: CGRect, placement: SpriteHitPlacement) -> CGRect {
    guard !normRect.isEmpty else { return .zero }
    let w = placement.spriteBounds.width
    let h = placement.spriteBounds.height
    let c = cos(placement.rotation)
    let s = sin(placement.rotation)
    let corners: [(CGFloat, CGFloat)] = [
      (normRect.minX, normRect.minY),
      (normRect.maxX, normRect.minY),
      (normRect.minX, normRect.maxY),
      (normRect.maxX, normRect.maxY),
    ]
    var minX = CGFloat.greatestFiniteMagnitude
    var maxX = -CGFloat.greatestFiniteMagnitude
    var minY = CGFloat.greatestFiniteMagnitude
    var maxY = -CGFloat.greatestFiniteMagnitude
    for (u, v) in corners {
      let dx = (u - placement.anchorPoint.x) * w * placement.scaleX
      let dy = (v - placement.anchorPoint.y) * h * placement.scaleY
      let vx = placement.position.x + dx * c - dy * s
      let vy = placement.position.y + dx * s + dy * c
      if vx < minX { minX = vx }
      if vx > maxX { maxX = vx }
      if vy < minY { minY = vy }
      if vy > maxY { maxY = vy }
    }
    let raw = CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    let hitClip = CGRect(
      x: stageView.minimumHitX,
      y: stageView.minimumHitY,
      width: max(0, stageView.bounds.width - stageView.minimumHitX),
      height: max(0, stageView.bounds.height - stageView.minimumHitY)
    )
    let clipped = raw.intersection(stageView.bounds).intersection(hitClip)
    return clipped.isNull ? .zero : clipped
  }

  private func currentSilhouetteViewGeometry() -> (boundingRect: CGRect, cursorBands: [CGRect]) {
    if let placement = currentSpriteHitPlacement(),
       let silhouette = resolveSpriteSilhouette(for: placement.cgImage, frameKey: placement.frameKey),
       !silhouette.normalizedOpaqueBounds.isEmpty {
      let bbox = viewRect(forNormalizedSpriteRect: silhouette.normalizedOpaqueBounds, placement: placement)
      let bands = silhouette.normalizedCursorBands.compactMap { normBand -> CGRect? in
        let r = viewRect(forNormalizedSpriteRect: normBand, placement: placement).integral
        return (r.width >= 2 && r.height >= 2) ? r : nil
      }
      return (bbox, bands.isEmpty && !bbox.isEmpty ? [bbox.integral] : bands)
    }
    return (.zero, [])
  }

  /// Tight view-local bounding rect of Naiwa's actual visible silhouette pixels (used for drop-approach & tracking).
  var currentInteractiveSilhouetteBoundingRect: CGRect {
    currentSilhouetteViewGeometry().boundingRect
  }

  /// Tight scanline cursor rects currently registered for Naiwa's visible silhouette (exposed for deterministic unit tests).
  var currentSilhouetteCursorBandsForTesting: [CGRect] {
    currentSilhouetteViewGeometry().cursorBands
  }

  /// True while the pointer is hovered over Naiwa, actively dragging, or holding a non-arrow pet cursor.
  var hasActiveHoverOrDragState: Bool {
    stageView.isPointerInsidePet || stageView.didDrag || lastCursorVisualState != nil
  }

  /// Missing, uncommitted and transparent pixels pass through.
  func bodyZone(at localPoint: NSPoint) -> PetBodyZone? {
    guard stageView.bounds.width > 1, stageView.bounds.height > 1 else { return nil }
    if localPoint.x < stageView.minimumHitX || localPoint.y < stageView.minimumHitY { return nil }
    if let occ = stageView.sprites.windowOcclusionScreenRect, let win = stageView.window {
      let screenPt = NSPoint(x: win.frame.origin.x + localPoint.x, y: win.frame.origin.y + localPoint.y)
      if occ.contains(screenPt) { return nil }
    }

    if let placement = currentSpriteHitPlacement(),
       let silhouette = resolveSpriteSilhouette(for: placement.cgImage, frameKey: placement.frameKey, forHit: true) {
      guard let (u, v) = spriteLocalUV(for: localPoint, placement: placement) else { return nil }
      guard silhouette.containsOpaque(u: u, v: v) else { return nil }
      if stageView.playback.displayedIntent == "peek.edge" {
        return v >= 0.55 ? .head : .belly
      }
      return v >= 0.60 ? .head : .belly
    }
    return nil
  }

  func isBodyDropTarget(at point: NSPoint) -> Bool {
    stageView.bounds.contains(point) && stageView.flightOverride == nil
      && !hasNonBodyInteractiveHit(at: point) && bodyZone(at: point) != nil
  }

  /// Layout proportions used only for previews and passive, button-free rub
  /// sampling. They must never grant cursor ownership, clicks or drops.
  func previewZone(at localPoint: NSPoint) -> PetBodyZone? {
    let canonicalH = stageView.bounds.height * stageView.renderedHeightRatio
    let groundY = stageView.bounds.midY - canonicalH * 0.5 + stageView.baseVerticalOffset
    let params = stageView.playback.currentFormManifest?.physicsParams ?? [:]
    let spriteH = canonicalH * CGFloat(params["growthScale"] ?? 1.0) / CGFloat(max(0.1, params["canvasOccupancy"] ?? 1.0))
    let spriteW = spriteH
    let baselineLift = spriteH * CGFloat(params["canonicalBaselineY"] ?? 0.05729)
    let spriteMinX = stageView.bounds.midX - spriteW * 0.5
    let spriteMinY = groundY + stageView.sprites.hopLiftOffset - baselineLift

    let u = (localPoint.x - spriteMinX) / max(1.0, spriteW)
    let v = (localPoint.y - spriteMinY) / max(1.0, spriteH)

    if stageView.playback.displayedIntent == "peek.edge" {
      guard v >= 0.18, v <= 0.82 else { return nil }
      let minU: CGFloat = (stageView.sprites.mirrorSign >= 0) ? 0.41 : 0.18
      let maxU: CGFloat = (stageView.sprites.mirrorSign >= 0) ? 0.82 : 0.59
      guard u >= minU, u <= maxU else { return nil }
      return v >= 0.55 ? .head : .belly
    }

    let seated = (stageView.playback.displayedIntent == "sit.ledge")
    let minV: CGFloat = seated ? 0.018 : 0.055
    let maxV: CGFloat = seated ? 0.875 : 0.895
    guard v >= minV, v <= maxV else { return nil }

    let centerU: CGFloat = seated ? 0.48 : 0.50
    let dx = abs(u - centerU)
    if v >= 0.60 {
      let t = min(1.0, max(0.0, (v - 0.60) / max(0.01, maxV - 0.60)))
      let halfW = 0.21 - t * 0.11 // tight pear head: 0.21 at shoulders -> 0.10 at crown
      return dx <= halfW ? .head : nil
    }
    if v < 0.32 {
      let halfW: CGFloat = seated ? 0.16 : 0.17
      return dx <= halfW ? .belly : nil
    }
    let halfW: CGFloat = seated ? 0.20 : 0.24
    return dx <= halfW ? .belly : nil
  }

  func hitTest(localPoint: CorePoint, for actorId: String) -> String? {
    guard actorId == self.stageView.actorId else { return nil }
    let pt = NSPoint(x: localPoint.x, y: localPoint.y)
    if pt.x < stageView.minimumHitX || pt.y < stageView.minimumHitY { return nil }
    if let occ = stageView.sprites.windowOcclusionScreenRect, let win = stageView.window {
      let screenPt = NSPoint(x: win.frame.origin.x + pt.x, y: win.frame.origin.y + pt.y)
      if occ.contains(screenPt) { return nil }
    }
    if stageView.showsLeftQuickAdd && stageView.quickAddAlpha > 0.1 && stageView.leftQuickAddRect.insetBy(dx: -6, dy: -6).contains(pt) {
      return "control.leftQuickAdd"
    }
    if let zone = bodyZone(at: pt) {
      return "body.\(zone.rawValue)"
    }
    return nil
  }

  /// True if `localPoint` hits a visible quick-add button or choice button (excludes main body silhouette).
  func hasNonBodyInteractiveHit(at localPoint: NSPoint) -> Bool {
    if localPoint.x < stageView.minimumHitX || localPoint.y < stageView.minimumHitY { return false }
    for btn in stageView.choiceButtons where btn.frame.contains(localPoint) {
      return true
    }
    if stageView.showsLeftQuickAdd && stageView.quickAddAlpha > 0.1 && stageView.leftQuickAddRect.insetBy(dx: -6, dy: -6).contains(localPoint) {
      return true
    }
    return false
  }

  /// True if `localPoint` hits Naiwa's visible pixel silhouette, visible quick-add control, or choice buttons.
  func hasInteractiveHit(at localPoint: NSPoint) -> Bool {
    for btn in stageView.choiceButtons where btn.frame.contains(localPoint) {
      return true
    }
    return hitTest(localPoint: CorePoint(x: localPoint.x, y: localPoint.y), for: stageView.actorId) != nil
  }

  func refreshSilhouetteTrackingAndCursorRectsIfNeeded(force: Bool = false) {
    let now = CACurrentMediaTime()
    let intentNow = stageView.playback.displayedIntent ?? "idle.front"
    if !force {
      let intentSettledChanged = (intentNow != lastSilhouetteRefreshIntent) && !stageView.playback.authoredSequence
      let needsSeed = lastSilhouetteTrackingRect.isEmpty
      if !needsSeed && !intentSettledChanged {
        // Never rebuild silhouettes, NSTrackingArea, or WindowServer cursor rects at 30–60Hz!
        guard (now - lastSilhouetteRefreshWallTime) >= 0.22 else { return }
        if !stageView.isPointerInsidePet && !stageView.didDrag {
          if let win = stageView.window {
            let mouse = NSEvent.mouseLocation
            guard win.frame.insetBy(dx: -48, dy: -48).contains(mouse) else { return }
          } else {
            return
          }
        }
      }
    }
    let curStart = CACurrentMediaTime()
    let geom = currentSilhouetteViewGeometry()
    let quickAddVisible = stageView.showsLeftQuickAdd && stageView.quickAddAlpha > 0.15
    let targetRect = geom.boundingRect.insetBy(dx: -2, dy: -2).intersection(stageView.bounds).integral
    let delta: CGFloat = lastSilhouetteTrackingRect.isEmpty
      ? (targetRect.isEmpty ? 0 : 999)
      : max(
          max(abs(targetRect.minX - lastSilhouetteTrackingRect.minX), abs(targetRect.maxX - lastSilhouetteTrackingRect.maxX)),
          max(abs(targetRect.minY - lastSilhouetteTrackingRect.minY), abs(targetRect.maxY - lastSilhouetteTrackingRect.maxY))
        )
    let sig = "\(Int(round(targetRect.minX / 4)))|\(Int(round(targetRect.minY / 4)))|\(Int(round(targetRect.width / 4)))|\(Int(round(targetRect.height / 4)))|\(quickAddVisible ? 1 : 0)|\(stageView.didDrag ? 1 : 0)|\(geom.cursorBands.count)"
    lastSilhouetteRefreshWallTime = now
    lastSilhouetteRefreshIntent = intentNow
    guard force || delta >= 4.0 || sig != lastSilhouetteCursorBandSignature else { return }
    lastSilhouetteTrackingRect = targetRect
    lastSilhouetteCursorBandSignature = sig
    stageView.updateTrackingAreas()
    stageView.window?.invalidateCursorRects(for: stageView)
    let curMs = (CACurrentMediaTime() - curStart) * 1000.0
    currentTickCursorMs += curMs
    PetPerfLogger.shared.recordCursorRectInvalidation(
      reason: force ? "force" : "silhouette_shift",
      bandCount: geom.cursorBands.count,
      ms: curMs
    )
  }

  /// Reinforces the sculpted hand cursor immediately on window-delivered pointer/cursor events.
  func reinforceCursorForWindowEvent(_ event: NSEvent) {
    let local = stageView.convert(event.locationInWindow, from: nil)
    applyClayCursor(for: local, forceSet: true)
  }

  /// Actively synchronizes hover cursor & passive PetRub sampling at pointer-move latency so
  /// moving onto Naiwa's exact visible silhouette immediately triggers the sculpted hand cursor
  /// and moving off cleanly yields control back to the desktop / underlying window!
  @discardableResult
  func syncExternalHoverCursor(
    localPoint: NSPoint,
    isInsideWindow: Bool,
    isMouseButtonPressed: Bool = false,
    now: TimeInterval = CACurrentMediaTime(),
    precomputedZone: PetBodyZone?? = nil
  ) -> Bool {
    if stageView.didDrag {
      stageView.petRubRecognizer.noteLiftDragStarted()
      let changed = (lastCursorVisualState != .grab)
      lastCursorVisualState = .grab
      if changed {
        activeGrabCursor.set()
        stageView.window?.invalidateCursorRects(for: stageView)
      }
      return true
    }
    if isMouseButtonPressed {
      // Axiom 1: Passive hover rubbing requires NO mouse button pressed (ignores drags in other apps / held presses).
      stageView.samplePetRubMotion(localPoint: localPoint, insideBody: false, isMouseButtonPressed: true, now: now)
      return false
    }
    guard isInsideWindow else {
      stageView.samplePetRubMotion(localPoint: localPoint, insideBody: false, isMouseButtonPressed: false, now: now)
      if stageView.isPointerInsidePet || lastCursorVisualState != nil {
        stageView.isPointerInsidePet = false
        if let prev = lastCursorVisualState, prev != .arrow {
          NSCursor.arrow.set()
        }
        lastCursorVisualState = nil
      }
      return false
    }
    if stageView.showsLeftQuickAdd && stageView.quickAddAlpha > 0.15 && stageView.leftQuickAddRect.insetBy(dx: -5, dy: -5).contains(localPoint) {
      stageView.samplePetRubMotion(localPoint: localPoint, insideBody: false, isMouseButtonPressed: false, now: now)
      let entered = !stageView.isPointerInsidePet || lastCursorVisualState != .quickAdd
      stageView.isPointerInsidePet = true
      lastCursorVisualState = .quickAdd
      if entered {
        NSCursor.pointingHand.set()
        stageView.window?.invalidateCursorRects(for: stageView)
      }
      return true
    }
    let resolvedZone: PetBodyZone?
    if let precomputedZone {
      resolvedZone = precomputedZone
    } else {
      resolvedZone = bodyZone(at: localPoint)
    }
    if let zone = resolvedZone {
      let seated = (stageView.playback.displayedIntent == "sit.ledge")
      let targetState: CursorVisualState = (customTouchCursor != nil) ? .customTouch : .zone(zone, seated)
      let targetCursor: NSCursor = customTouchCursor ?? PetCursorKit.cursor(for: zone, isSeated: seated)
      let entered = !stageView.isPointerInsidePet || lastCursorVisualState != targetState
      stageView.isPointerInsidePet = true
      lastCursorVisualState = targetState
      if entered {
        targetCursor.set()
        refreshSilhouetteTrackingAndCursorRectsIfNeeded(force: true)
      }
      // Axiom 1: Back-and-forth gentle rubbing works smoothly across the ENTIRE pet body silhouette!
      stageView.samplePetRubMotion(localPoint: localPoint, insideBody: true, isMouseButtonPressed: false, now: now)
      return true
    }
    // Preserve passive strokes across gaps in mask production. A committed
    // transparent pixel still ends the stroke. This path always passes through.
    let waitingForMask = currentSpriteHitPlacement().map { !hasUsableSilhouette(for: $0) } ?? true
    let passiveStroke = waitingForMask && stageView.playback.currentFormManifest != nil
      && stageView.sprites.windowOcclusionScreenRect == nil && previewZone(at: localPoint) != nil
    stageView.samplePetRubMotion(localPoint: localPoint, insideBody: passiveStroke, isMouseButtonPressed: false, now: now)
    if stageView.isPointerInsidePet || lastCursorVisualState != nil {
      stageView.isPointerInsidePet = false
      if let prev = lastCursorVisualState, prev != .arrow {
        NSCursor.arrow.set()
      }
      lastCursorVisualState = nil
    }
    return false
  }

  func applyClayCursor(for localPoint: NSPoint, forceSet: Bool) {
    if stageView.didDrag {
      stageView.isPointerInsidePet = true
      if forceSet || lastCursorVisualState != .grab {
        lastCursorVisualState = .grab
        activeGrabCursor.set()
      }
      return
    }
    if stageView.showsLeftQuickAdd && stageView.quickAddAlpha > 0.15 && stageView.leftQuickAddRect.insetBy(dx: -5, dy: -5).contains(localPoint) {
      stageView.isPointerInsidePet = true
      if forceSet || lastCursorVisualState != .quickAdd {
        lastCursorVisualState = .quickAdd
        NSCursor.pointingHand.set()
      }
      return
    }
    if let zone = bodyZone(at: localPoint) {
      stageView.isPointerInsidePet = true
      let targetState: CursorVisualState
      let targetCursor: NSCursor
      if let customTouchCursor {
        targetState = .customTouch
        targetCursor = customTouchCursor
      } else {
        let seated = (stageView.playback.displayedIntent == "sit.ledge")
        targetState = .zone(zone, seated)
        targetCursor = PetCursorKit.cursor(for: zone, isSeated: seated)
      }
      if forceSet || lastCursorVisualState != targetState {
        lastCursorVisualState = targetState
        targetCursor.set()
      }
      return
    }
    stageView.isPointerInsidePet = false
    if let prev = lastCursorVisualState, prev != .arrow {
      NSCursor.arrow.set()
    }
    lastCursorVisualState = nil
  }

  // MARK: - Stage coordination

  func rebuildTrackingAreas() {
    for old in customTrackingAreas {
      stageView.removeTrackingArea(old)
    }
    customTrackingAreas.removeAll()
    // Scope NSTrackingArea strictly to Naiwa's tight visible silhouette (OMIT `.inVisibleRect`, which
    // otherwise expands tracking across the entire 392x392 transparent panel and fires `cursorUpdate`
    // in empty air 100pt away from Naiwa!).
    let silRect: CGRect
    if !lastSilhouetteTrackingRect.isEmpty && stageView.bounds.intersects(lastSilhouetteTrackingRect) {
      silRect = lastSilhouetteTrackingRect.intersection(stageView.bounds).integral
    } else {
      silRect = currentSilhouetteViewGeometry().boundingRect.insetBy(dx: -2, dy: -2).intersection(stageView.bounds).integral
    }
    let trackRect = (silRect.width >= 4 && silRect.height >= 4) ? silRect : stageView.bounds
    let bodyArea = NSTrackingArea(
      rect: trackRect,
      options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways],
      owner: stageView,
      userInfo: nil
    )
    stageView.addTrackingArea(bodyArea)
    customTrackingAreas.append(bodyArea)

    if stageView.showsLeftQuickAdd && stageView.quickAddAlpha > 0.15 {
      let quickRect = stageView.leftQuickAddRect.insetBy(dx: -5, dy: -5).intersection(stageView.bounds).integral
      if quickRect.width >= 4 && quickRect.height >= 4 {
        let quickArea = NSTrackingArea(
          rect: quickRect,
          options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways],
          owner: stageView,
          userInfo: nil
        )
        stageView.addTrackingArea(quickArea)
        customTrackingAreas.append(quickArea)
      }
    }
  }

  func rebuildCursorRects() {
    // Register tight horizontal scanline cursor rects tracing Naiwa's exact visible alpha silhouette
    // so macOS WindowServer reliably switches to our sculpted hand cursor right at Naiwa's body contour!
    stageView.discardCursorRects()
    let targetCursor = stageView.didDrag ? activeGrabCursor : activeTouchCursor
    let bands = currentSilhouetteViewGeometry().cursorBands
    for band in bands where band.width >= 2 && band.height >= 2 {
      stageView.addCursorRect(band, cursor: targetCursor)
    }
    if stageView.showsLeftQuickAdd && stageView.quickAddAlpha > 0.15 {
      let quickRect = stageView.leftQuickAddRect.insetBy(dx: -4, dy: -4).intersection(stageView.bounds).integral
      if quickRect.width >= 2 && quickRect.height >= 2 {
        stageView.addCursorRect(quickRect, cursor: .pointingHand)
      }
    }
  }
}
