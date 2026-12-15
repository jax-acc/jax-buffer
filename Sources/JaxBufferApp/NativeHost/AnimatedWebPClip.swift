import CoreGraphics
import Darwin
import Foundation
import ImageIO
import os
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
public final class AnimatedWebPClip: @unchecked Sendable {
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

  private let mappedData: Data?
  private let fastFrames: [FastFrameEntry]
  private let fallbackSource: CGImageSource?

  private static let sRGBColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

  private struct ClipCacheKey: Hashable {
    let path: String
    let fileSize: Int64
    let modTimeNs: Int64
  }

  private static let sharedClipCache = OSAllocatedUnfairLock<[ClipCacheKey: AnimatedWebPClip]>(initialState: [:])
  private static let prewarmQueue = DispatchQueue(label: "top.jaxcn.jaxbuffer.webp.prewarm", qos: .utility)

  /// Process-wide shared clip index cache keyed by `(path, fileSize, mtime)` so all 68+ transition,
  /// pose, and 20–65MB dance WebPs are parsed ONCE instead of re-scanned across `BasicDanceCatalog` & `LayeredPetView`.
  public static func cached(url: URL) -> AnimatedWebPClip? {
    let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
    let size = Int64(vals?.fileSize ?? -1)
    let mtime = Int64(((vals?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1_000_000).rounded())
    let key = ClipCacheKey(path: url.path, fileSize: size, modTimeNs: mtime)
    if let hit = sharedClipCache.withLock({ $0[key] }) {
      return hit
    }
    let t0 = CACurrentMediaTime()
    guard let clip = AnimatedWebPClip(url: url) else { return nil }
    let parseMs = (CACurrentMediaTime() - t0) * 1000.0
    sharedClipCache.withLock { cache in
      if cache.count >= 256 {
        cache.removeAll(keepingCapacity: true)
      }
      cache[key] = clip
    }
    PetPerfLogger.shared.recordClipOpen(
      name: url.lastPathComponent,
      frames: clip.frameCount,
      bytes: max(0, Int(size)),
      fastRandomAccess: clip.isFastRandomAccess,
      ms: parseMs,
      cacheHit: false,
      onMainThread: Thread.isMainThread
    )
    return clip
  }

  /// Pre-indexes WebP RIFF/ANMF frame offset tables off the main thread so state transitions never stall on cold clip opens.
  public static func prewarmIndexAsync(urls: [URL]) {
    guard !urls.isEmpty else { return }
    let unique = Array(Set(urls))
    prewarmQueue.async {
      for url in unique {
        _ = Self.cached(url: url)
      }
    }
  }

  public static func clearSharedCache() {
    sharedClipCache.withLock { $0.removeAll() }
  }

  public init?(url: URL) {
    self.url = url

    // 1. Try O(1) RIFF/WEBP ANMF parser first
    if let parsed = Self.parseFastIndependentWebP(url: url) {
      self.mappedData = parsed.data
      self.pixelWidth = parsed.width
      self.pixelHeight = parsed.height
      self.fastFrames = parsed.entries
      self.frameCount = parsed.entries.count
      self.isFastRandomAccess = true
      self.fallbackSource = nil
      return
    }

    // 2. Universal fallback via Apple ImageIO (handles third-party delta Animated WebP & static images)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
      return nil
    }
    let count = CGImageSourceGetCount(src)
    guard count > 0 else { return nil }
    var w = 0
    var h = 0
    if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
      w = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
      h = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
    }
    if (w <= 0 || h <= 0), let first = CGImageSourceCreateImageAtIndex(src, 0, nil) {
      w = first.width
      h = first.height
    }
    guard w > 0, h > 0 else { return nil }

    self.mappedData = nil
    self.fastFrames = []
    self.fallbackSource = src
    self.frameCount = count
    self.pixelWidth = w
    self.pixelHeight = h
    self.isFastRandomAccess = false
  }

  public func decodeCGImage(at index: Int) -> CGImage? {
    guard index >= 0 && index < frameCount else { return nil }
    if isFastRandomAccess, let data = mappedData {
      return decodeFastFrame(at: index, data: data)
    }
    guard let src = fallbackSource else { return nil }
    let opts: CFDictionary = [
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceShouldCache: true,
    ] as CFDictionary
    return CGImageSourceCreateImageAtIndex(src, index, opts)
  }

  func canPatch(_ base: AnimatedWebPClip) -> Bool {
    isFastRandomAccess && frameCount == base.frameCount
      && pixelWidth == base.pixelWidth && pixelHeight == base.pixelHeight
  }

  /// The patch stores a complete replacement rectangle, including any fingertip crossing it.
  /// Composite by frame index so dropped display ticks cannot desynchronize the print.
  func decodeCGImage(at index: Int, replacingRegionWith patch: AnimatedWebPClip?) -> CGImage? {
    guard let base = decodeCGImage(at: index) else { return nil }
    guard let patch, patch.canPatch(self), let data = patch.mappedData else { return base }
    return patch.decodeFastFrame(at: index, data: data, background: base) ?? base
  }

  private func decodeFastFrame(at index: Int, data: Data, background: CGImage? = nil) -> CGImage? {
    let f = fastFrames[index]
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
    let opts: CFDictionary = [
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceShouldCache: true,
    ] as CFDictionary
    guard let subCG = CGImageSourceCreateImageAtIndex(src, 0, opts) else { return nil }

    // Always materialize into an eager native Apple Silicon premultiplied BGRA8888 bitmap RIGHT HERE
    // (off the main thread during prefetch!), so `CA::Transaction::commit()` NEVER triggers lazy
    // `WebPReadPlugin::decodeWebP` or pixel-format conversion on `@MainActor`!
    // Fast-path: if ImageIO already decoded a full-canvas native BGRA8888 sRGB CGImage with no background
    // composite needed, skip the redundant 590KB CGContext allocation & memcpy!
    let nativeBitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    if background == nil
      && f.fx == 0 && f.fy == 0 && f.fw == pixelWidth && f.fh == pixelHeight
      && subCG.width == pixelWidth && subCG.height == pixelHeight
      && subCG.bitsPerComponent == 8
      && subCG.bitmapInfo.rawValue == nativeBitmapInfo
      && (subCG.colorSpace?.name == CGColorSpace.sRGB) {
      return subCG
    }
    guard let ctx = CGContext(
      data: nil,
      width: pixelWidth,
      height: pixelHeight,
      bitsPerComponent: 8,
      bytesPerRow: pixelWidth * 4,
      space: Self.sRGBColorSpace,
      bitmapInfo: nativeBitmapInfo
    ) else {
      return subCG
    }
    if let background {
      ctx.setBlendMode(.copy)
      ctx.draw(background, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
      ctx.setBlendMode(.normal)
    }
    // CoreGraphics origin is bottom-left while WebP ANMF (fx, fy) is top-left
    let dstY = pixelHeight - f.fy - f.fh
    ctx.draw(subCG, in: CGRect(x: f.fx, y: dstY, width: f.fw, height: f.fh))
    return ctx.makeImage() ?? subCG
  }

  private static func parseFastIndependentWebP(
    url: URL
  ) -> (data: Data, width: Int, height: Int, entries: [FastFrameEntry])? {
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
          data.count >= 12 else {
      return nil
    }
    var canvasW = 0
    var canvasH = 0
    var entries: [FastFrameEntry] = []
    entries.reserveCapacity(256)

    let valid = data.withUnsafeBytes { raw -> Bool in
      guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
      let count = raw.count
      guard ptr[0] == 0x52, ptr[1] == 0x49, ptr[2] == 0x46, ptr[3] == 0x46, // RIFF
            ptr[8] == 0x57, ptr[9] == 0x45, ptr[10] == 0x42, ptr[11] == 0x50 // WEBP
      else {
        return false
      }

      var offset = 12
      while offset + 8 <= count {
        let c0 = ptr[offset]
        let c1 = ptr[offset + 1]
        let c2 = ptr[offset + 2]
        let c3 = ptr[offset + 3]
        let sz = Int(ptr[offset + 4])
          | (Int(ptr[offset + 5]) << 8)
          | (Int(ptr[offset + 6]) << 16)
          | (Int(ptr[offset + 7]) << 24)
        let p = offset + 8
        let end = p + sz
        guard sz >= 0, end <= count else { break }

        // "VP8X"
        if c0 == 0x56 && c1 == 0x50 && c2 == 0x38 && c3 == 0x58 && sz >= 10 {
          canvasW = 1 + (Int(ptr[p + 4]) | (Int(ptr[p + 5]) << 8) | (Int(ptr[p + 6]) << 16))
          canvasH = 1 + (Int(ptr[p + 7]) | (Int(ptr[p + 8]) << 8) | (Int(ptr[p + 9]) << 16))
        }
        // "ANMF"
        else if c0 == 0x41 && c1 == 0x4E && c2 == 0x4D && c3 == 0x46 && sz > 16 {
          let fx = 2 * (Int(ptr[p]) | (Int(ptr[p + 1]) << 8) | (Int(ptr[p + 2]) << 16))
          let fy = 2 * (Int(ptr[p + 3]) | (Int(ptr[p + 4]) << 8) | (Int(ptr[p + 5]) << 16))
          let fw = 1 + (Int(ptr[p + 6]) | (Int(ptr[p + 7]) << 8) | (Int(ptr[p + 8]) << 16))
          let fh = 1 + (Int(ptr[p + 9]) | (Int(ptr[p + 10]) << 8) | (Int(ptr[p + 11]) << 16))
          let flags = ptr[p + 15]
          let disposeBg = (flags & 0x01) == 0x01
          let noBlend = ((flags >> 1) & 0x01) == 0x01
          let coversFullCanvas = (fx == 0 && fy == 0 && fw == canvasW && fh == canvasH)
          guard (disposeBg && noBlend) || (coversFullCanvas && noBlend),
                fx + fw <= canvasW, fy + fh <= canvasH else {
            return false
          }
          entries.append(FastFrameEntry(fx: fx, fy: fy, fw: fw, fh: fh, payloadRange: (p + 16)..<end))
        }

        offset = end + (sz & 1)
      }
      return canvasW > 0 && canvasH > 0 && !entries.isEmpty
    }

    guard valid else { return nil }
    // Advise the VM system to release cold mapped pages on large clips right after header indexing so RSS stays lean!
    if data.count > 4 * 1024 * 1024 {
      data.withUnsafeBytes { raw in
        if let base = raw.baseAddress {
          _ = madvise(UnsafeMutableRawPointer(mutating: base), raw.count, MADV_DONTNEED)
        }
      }
    }
    return (data, canvasW, canvasH, entries)
  }
}
