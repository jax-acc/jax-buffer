import Cocoa
import PetCore

/// Resolves and caches bespoke 3D matte-clay prop PNGs (`props/*.png`) from the active `PackRegistry`
/// or built-in pack bundle, allowing both the parabolic snack tosser and Quick Card / plugin micro-cards
/// to render true 3D art automatically the moment assets are present on disk.
@MainActor
public enum ClayPropAssetCache {
  private static var cache: [String: NSImage] = [:]
  private static var missingPaths: Set<String> = []
  private static var searchRoots: [URL] = []

  public static func configure(packRegistry: PackRegistry) {
    let nextRoots = packRegistry.prioritizedAssetDirectories
    if nextRoots != searchRoots {
      searchRoots = nextRoots
      cache.removeAll()
      missingPaths.removeAll()
    }
  }

  public static func image(relativePath: String) -> NSImage? {
    if let hit = cache[relativePath] { return hit }
    if missingPaths.contains(relativePath) { return nil }
    var candidateURLs: [URL] = searchRoots.map {
      $0.appendingPathComponent("images", isDirectory: true).appendingPathComponent(relativePath)
    }
    if let bundleRoot = Bundle.module.resourceURL {
      candidateURLs.append(
        bundleRoot
          .appendingPathComponent("BuiltInPacks/default_naiwa/images", isDirectory: true)
          .appendingPathComponent(relativePath)
      )
    }
    if let mainRoot = Bundle.main.resourceURL {
      candidateURLs.append(
        mainRoot
          .appendingPathComponent("BuiltInPacks/default_naiwa/images", isDirectory: true)
          .appendingPathComponent(relativePath)
      )
    }
    for url in candidateURLs where FileManager.default.fileExists(atPath: url.path) {
      if let img = NSImage(contentsOf: url) {
        cache[relativePath] = img
        return img
      }
    }
    missingPaths.insert(relativePath)
    return nil
  }

  public static func snackImage(for snack: SnackKind) -> NSImage? {
    image(relativePath: snack.propAssetRelativePath)
  }

  public static func clearCache() {
    cache.removeAll()
    missingPaths.removeAll()
  }
}

/// Lightweight, click-through, self-terminating parabolic snack toss FX window (`52×52pt`).
/// Renders bespoke 3D matte-clay prop PNGs when present (gracefully falling back to warm-clay vectors)
/// and tears down its 60fps timer & panel immediately upon reaching Naiwa's mouth (zero steady-state CPU!).
@MainActor
public final class ClaySnackTossController {
  public static let shared = ClaySnackTossController()

  private var panel: NSPanel?
  private var snackView: _ClaySnackVectorView?
  private var flightTimer: Timer?
  private var startTime: CFTimeInterval = 0
  private var duration: TimeInterval = 0.34
  private var fromOrigin: NSPoint = .zero
  private var toOrigin: NSPoint = .zero
  private var arcControlY: CGFloat = 0
  private var onArrived: (@MainActor () -> Void)?

  private init() {}

  public func cancel() {
    flightTimer?.invalidate()
    flightTimer = nil
    onArrived = nil
    panel?.orderOut(nil)
  }

  public func toss(
    snack: SnackKind,
    from startCenter: NSPoint,
    to targetCenter: NSPoint,
    maxDuration: TimeInterval = 0.42,
    onArrived: @escaping @MainActor () -> Void
  ) {
    cancel()
    let dim: CGFloat = 52.0
    let from = NSPoint(x: startCenter.x - dim * 0.5, y: startCenter.y - dim * 0.5)
    let to = NSPoint(x: targetCenter.x - dim * 0.5, y: targetCenter.y - dim * 0.5)
    let dist = hypot(to.x - from.x, to.y - from.y)
    let peakAbove = min(135.0, max(55.0, dist * 0.28))
    let peakY = max(from.y, to.y) + peakAbove

    fromOrigin = from
    toOrigin = to
    arcControlY = 2.0 * peakY - 0.5 * (from.y + to.y)
    duration = min(maxDuration, max(0.22, 0.22 + Double(dist) / 2600.0))
    startTime = CACurrentMediaTime()
    self.onArrived = onArrived

    let p: NSPanel
    let v: _ClaySnackVectorView
    if let existing = panel, let existingView = snackView {
      p = existing
      v = existingView
    } else {
      let created = NSPanel(
        contentRect: NSRect(origin: from, size: NSSize(width: dim, height: dim)),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
      )
      created.isFloatingPanel = true
      created.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.floatingWindow)) + 4)
      created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      created.backgroundColor = .clear
      created.isOpaque = false
      created.hasShadow = false
      created.hidesOnDeactivate = false
      created.ignoresMouseEvents = true
      let view = _ClaySnackVectorView(frame: NSRect(x: 0, y: 0, width: dim, height: dim))
      view.wantsLayer = true
      created.contentView = view
      panel = created
      snackView = view
      p = created
      v = view
    }

    v.snack = snack
    v.propImage = ClayPropAssetCache.snackImage(for: snack)
    v.needsDisplay = true
    v.layer?.transform = CATransform3DIdentity
    p.alphaValue = 1.0
    p.setFrameOrigin(from)
    p.orderFrontRegardless()

    let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.stepFlight()
      }
    }
    t.tolerance = 0.002
    RunLoop.main.add(t, forMode: .common)
    flightTimer = t
  }

  private func stepFlight() {
    guard let p = panel, let v = snackView else {
      cancel()
      return
    }
    let elapsed = CACurrentMediaTime() - startTime
    let u = CGFloat(max(0.0, min(1.0, elapsed / max(0.05, duration))))
    let inv = 1.0 - u

    let x = fromOrigin.x + (toOrigin.x - fromOrigin.x) * u
    let y = inv * inv * fromOrigin.y + 2.0 * inv * u * arcControlY + u * u * toOrigin.y
    p.setFrameOrigin(NSPoint(x: round(x), y: round(y)))

    // Playful tumble spin + shrink right as it enters Naiwa's mouth
    let scale: CGFloat = (u > 0.78) ? max(0.35, 1.0 - (u - 0.78) / 0.22 * 0.65) : (0.92 + 0.16 * sin(u * .pi))
    let angle = -u * .pi * 1.4
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    v.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
    v.layer?.position = CGPoint(x: v.bounds.midX, y: v.bounds.midY)
    var transform = CATransform3DIdentity
    transform = CATransform3DRotate(transform, angle, 0, 0, 1)
    transform = CATransform3DScale(transform, scale, scale, 1)
    v.layer?.transform = transform
    CATransaction.commit()

    if u >= 1.0 {
      let cb = onArrived
      flightTimer?.invalidate()
      flightTimer = nil
      onArrived = nil
      p.orderOut(nil)
      cb?()
    }
  }
}

@MainActor
private final class _ClaySnackVectorView: NSView {
  var snack: SnackKind = .oatBiscuit
  var propImage: NSImage? = nil

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.setShadow(
      offset: CGSize(width: 0, height: -2),
      blur: 4,
      color: NSColor(calibratedRed: 0.20, green: 0.15, blue: 0.08, alpha: 0.25).cgColor
    )

    if let propImage {
      NSGraphicsContext.current?.imageInterpolation = .high
      propImage.draw(in: bounds.insetBy(dx: 4, dy: 4), from: .zero, operation: .sourceOver, fraction: 1.0)
      return
    }

    let cx = bounds.midX
    let cy = bounds.midY
    switch snack {
    case .oatBiscuit:
      let r = CGRect(x: cx - 12, y: cy - 10, width: 24, height: 20)
      let path = NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7)
      NSColor(calibratedRed: 0.89, green: 0.71, blue: 0.42, alpha: 1.0).setFill()
      path.fill()
      NSColor(calibratedRed: 0.62, green: 0.44, blue: 0.22, alpha: 0.85).setStroke()
      path.lineWidth = 1.6
      path.stroke()
      NSColor(calibratedRed: 0.54, green: 0.37, blue: 0.18, alpha: 0.75).setFill()
      for (dx, dy) in [(-5.0, 2.5), (4.5, 3.0), (0.0, -3.5), (5.5, -2.5), (-4.0, -3.0)] {
        NSBezierPath(ovalIn: CGRect(x: cx + dx - 1.3, y: cy + dy - 1.3, width: 2.6, height: 2.6)).fill()
      }

    case .vitalJuice:
      let cup = NSBezierPath(roundedRect: CGRect(x: cx - 8.5, y: cy - 11, width: 17, height: 19), xRadius: 4.5, yRadius: 4.5)
      NSColor(calibratedRed: 0.94, green: 0.72, blue: 0.24, alpha: 1.0).setFill()
      cup.fill()
      NSColor(calibratedRed: 0.58, green: 0.40, blue: 0.14, alpha: 0.85).setStroke()
      cup.lineWidth = 1.5
      cup.stroke()
      let lid = NSBezierPath(roundedRect: CGRect(x: cx - 10, y: cy + 5.5, width: 20, height: 4.5), xRadius: 2.2, yRadius: 2.2)
      NSColor(calibratedRed: 0.98, green: 0.95, blue: 0.88, alpha: 1.0).setFill()
      lid.fill()
      ctx.setStrokeColor(NSColor(calibratedRed: 0.85, green: 0.42, blue: 0.30, alpha: 1.0).cgColor)
      ctx.setLineWidth(2.4)
      ctx.setLineCap(.round)
      ctx.move(to: CGPoint(x: cx + 1.5, y: cy + 9.5))
      ctx.addLine(to: CGPoint(x: cx + 5.5, y: cy + 16.0))
      ctx.strokePath()

    case .creamCandy:
      let leftWing = NSBezierPath()
      leftWing.move(to: CGPoint(x: cx - 7, y: cy))
      leftWing.line(to: CGPoint(x: cx - 15, y: cy + 6))
      leftWing.line(to: CGPoint(x: cx - 15, y: cy - 6))
      leftWing.close()
      let rightWing = NSBezierPath()
      rightWing.move(to: CGPoint(x: cx + 7, y: cy))
      rightWing.line(to: CGPoint(x: cx + 15, y: cy + 6))
      rightWing.line(to: CGPoint(x: cx + 15, y: cy - 6))
      rightWing.close()
      NSColor(calibratedRed: 0.94, green: 0.78, blue: 0.56, alpha: 0.95).setFill()
      leftWing.fill()
      rightWing.fill()

      let body = NSBezierPath(ovalIn: CGRect(x: cx - 9, y: cy - 8.5, width: 18, height: 17))
      NSColor(calibratedRed: 0.98, green: 0.92, blue: 0.78, alpha: 1.0).setFill()
      body.fill()
      NSColor(calibratedRed: 0.86, green: 0.56, blue: 0.24, alpha: 0.9).setStroke()
      body.lineWidth = 1.6
      body.stroke()

    case .mysteryChili:
      let chili = NSBezierPath()
      chili.move(to: CGPoint(x: cx - 9, y: cy - 8))
      chili.curve(to: CGPoint(x: cx + 9, y: cy + 7), controlPoint1: CGPoint(x: cx + 2, y: cy - 11), controlPoint2: CGPoint(x: cx + 12, y: cy - 2))
      chili.curve(to: CGPoint(x: cx - 9, y: cy - 8), controlPoint1: CGPoint(x: cx + 3, y: cy + 9), controlPoint2: CGPoint(x: cx - 2, y: cy + 1))
      chili.close()
      NSColor(calibratedRed: 0.84, green: 0.30, blue: 0.22, alpha: 1.0).setFill()
      chili.fill()
      NSColor(calibratedRed: 0.52, green: 0.16, blue: 0.12, alpha: 0.85).setStroke()
      chili.lineWidth = 1.4
      chili.stroke()
      ctx.setStrokeColor(NSColor(calibratedRed: 0.44, green: 0.54, blue: 0.24, alpha: 1.0).cgColor)
      ctx.setLineWidth(2.2)
      ctx.setLineCap(.round)
      ctx.move(to: CGPoint(x: cx + 7.5, y: cy + 7.5))
      ctx.addLine(to: CGPoint(x: cx + 11.5, y: cy + 12.5))
      ctx.strokePath()

    case .warmMilk:
      let mug = NSBezierPath(roundedRect: CGRect(x: cx - 10, y: cy - 10, width: 18, height: 18), xRadius: 5, yRadius: 5)
      NSColor(calibratedRed: 0.97, green: 0.95, blue: 0.90, alpha: 1.0).setFill()
      mug.fill()
      NSColor(calibratedRed: 0.72, green: 0.64, blue: 0.54, alpha: 0.9).setStroke()
      mug.lineWidth = 1.6
      mug.stroke()
      let handle = NSBezierPath(ovalIn: CGRect(x: cx + 6, y: cy - 5, width: 7, height: 9))
      handle.lineWidth = 1.8
      handle.stroke()

    case .poppingCandy:
      let bag = NSBezierPath(roundedRect: CGRect(x: cx - 10, y: cy - 11, width: 20, height: 22), xRadius: 5, yRadius: 5)
      NSColor(calibratedRed: 0.95, green: 0.77, blue: 0.34, alpha: 1.0).setFill()
      bag.fill()
      NSColor(calibratedRed: 0.66, green: 0.42, blue: 0.16, alpha: 0.9).setStroke()
      bag.lineWidth = 1.5
      bag.stroke()
      NSColor(calibratedRed: 0.98, green: 0.96, blue: 0.88, alpha: 1.0).setFill()
      for (dx, dy) in [(-4.0, 3.0), (4.0, 4.0), (0.0, -2.0), (-3.0, -5.0), (4.5, -4.0)] {
        NSBezierPath(ovalIn: CGRect(x: cx + dx - 1.7, y: cy + dy - 1.7, width: 3.4, height: 3.4)).fill()
      }
    }
  }
}
