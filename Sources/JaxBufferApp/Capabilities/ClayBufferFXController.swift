import AppKit
import BufferDomain
import ImageIO
import PetCore
import QuartzCore
import SwiftUI

/// Tiered belly fullness level driving post-swallow digestion FX and INFP Naiwa reactions.
public enum BufferBellyFullnessTier: String, Sendable, Equatable {
  case empty
  case cozy
  case snug
  case stuffed

  public init(bellyCount: Int) {
    switch bellyCount {
    case ...0: self = .empty
    case 1...3: self = .cozy
    case 4...6: self = .snug
    default: self = .stuffed
    }
  }
}

/// Self-terminating 60fps matte-clay FX engine for Buffer Charge:
/// 1. Parabolic mini-card flight (`flyCard`) between workbench/flyout and desktop Naiwa's mouth.
/// 2. Strictly click-through, non-activating external drop-landing confirmation FX right at the
///    target input box's `screenPoint` (ripple + warm clay sparks + tiny paper-dart pill).
/// 3. Floating desk-side quick-spit card when Naiwa shakes out a belly card while the workbench
///    window is closed, allowing immediate drag-out delivery or 1-click copy.
@MainActor
public final class ClayBufferFXController {
  public static let shared = ClayBufferFXController()

  public enum FlightDirection: Sendable, Equatable {
    case toPet
    case fromPet
  }

  public struct ExternalDropFXRecord: Equatable, Sendable {
    public let screenPoint: NSPoint
    public let targetAppName: String?
    public let needsAccessibilityForText: Bool
  }

  struct CardPresentation: Equatable {
    let bodyFrame: Int
    let center: CGPoint
    let mouth: CGPoint
    let scaleX: CGFloat
    let scaleY: CGFloat
    let angle: CGFloat
    let opacity: CGFloat
  }
  private(set) var currentCard: CardPresentation?
  private(set) var flightStarts = 0
  private(set) var flightCompletions = 0
  private var inboundPerformance: UUID?
  private var liftFlight: LiftSessionToken?

  func cancelSpit(for token: LiftSessionToken) {
    if liftFlight == token { cancelFlight() }
  }

  func cancelSwallow(_ performance: UUID) {
    if inboundPerformance == performance { cancelFlight() }
  }

  /// The incoming panel has no timer. Its geometry is sampled inside the body's CATransaction.
  func presentSwallow(
    _ request: PlaybackFrameRequest, phase: PlaybackTimelineEvaluator.CardPhase,
    item: BufferItem, from origin: CGPoint, mouth: CGPoint, theme: UIThemeManifest
  ) {
    let id = request.identity
    guard id.segmentKind == .body, id.resolvedIntent == "plugin.buffer.swallow" else { return }
    guard phase.opacity > 0 else {
      if inboundPerformance == id.performanceID {
        flightCompletions += 1
        cancelFlight()
      }
      return
    }
    if inboundPerformance != id.performanceID {
      guard request.frameIndex < 34 else { return }
      flyCard(item: item, direction: .toPet, from: origin, to: mouth, theme: theme, onArrived: {})
      inboundPerformance = id.performanceID
    }
    guard let panel = flightPanel, let view = flightView else { return }
    let approach: CGFloat, absorb: CGFloat
    switch phase {
    case .approaching(let p): approach = min(1, CGFloat(p) * 36 / 35); absorb = 0
    case .visibleContact: approach = 1; absorb = 0
    case .absorbing(let p): approach = 1; absorb = CGFloat(p)
    case .hidden: return
    }
    let u = approach * approach * (1.42 - 0.42 * approach)
    let dx = mouth.x - origin.x, dy = mouth.y - origin.y
    let rise = min(128, max(38, hypot(dx, dy) * 0.22))
    let center = CGPoint(x: origin.x + dx * u, y: origin.y + dy * u + 4 * rise * u * (1 - u))
    let sx = (1 - 0.67 * u) * (1 - 0.94 * absorb)
    let sy = (1 - 0.61 * u) * (1 - 0.98 * absorb)
    let angle = (dx < 0 ? 1.0 : -1.0) * (0.22 * u + absorb * 1.22)
    let alpha = CGFloat(phase.opacity)
    panel.setFrameOrigin(NSPoint(x: center.x - view.bounds.midX, y: center.y - view.bounds.midY))
    transformCard(panel, view, scaleX: sx, scaleY: sy, angle: angle, alpha: alpha)
    currentCard = CardPresentation(bodyFrame: request.frameIndex, center: center, mouth: mouth,
                                   scaleX: sx, scaleY: sy, angle: angle, opacity: alpha)
  }

  public private(set) var lastFlightDirectionForTesting: FlightDirection?
  public private(set) var lastExternalDropFXForTesting: ExternalDropFXRecord?
  private var quickSpitItemID: String?
  public var quickSpitItemIdForTesting: String? { quickSpitItemID }

  private var flightPanel: NSPanel?
  private var flightView: _ClayBufferFlightCardView?
  private var flightTimer: Timer?
  private var flightStartTime: CFTimeInterval = 0
  private var flightDuration: TimeInterval = 0.34
  private var flightFrom: NSPoint = .zero
  private var flightTo: NSPoint = .zero
  private var flightControlY: CGFloat = 0
  private var flightDirection: FlightDirection = .toPet
  private var flightOnArrived: (@MainActor () -> Void)?

  private(set) var landingFXPanels: [NSPanel] = []
  private var quickSpitPanel: _ClayQuickSpitPanel?

  private init() {}

  public var isQuickSpitCardVisible: Bool {
    quickSpitPanel?.isVisible == true || quickSpitItemID != nil
  }

  public func resetTestingState() {
    cancelAll()
    flightStarts = 0
    flightCompletions = 0
    lastFlightDirectionForTesting = nil
    lastExternalDropFXForTesting = nil
    quickSpitItemID = nil
  }

  public func cancelAll() {
    cancelFlight()
    for p in landingFXPanels { p.orderOut(nil) }
    landingFXPanels.removeAll()
    dismissQuickSpitCard()
  }

  public func cancelFlight() {
    currentCard = nil
    inboundPerformance = nil
    liftFlight = nil
    flightTimer?.invalidate()
    flightTimer = nil
    flightOnArrived = nil
    flightPanel?.orderOut(nil)
  }

  // MARK: - 1. 60fps Parabolic Mini Energy Card Flight

  public func flyCard(
    item: BufferItem,
    direction: FlightDirection,
    from startCenter: NSPoint,
    to targetCenter: NSPoint,
    theme: UIThemeManifest,
    maxDuration: TimeInterval = 0.38,
    lift: LiftSessionToken? = nil,
    onArrived: @escaping @MainActor () -> Void
  ) {
    lastFlightDirectionForTesting = direction
    flightStarts += 1
    cancelFlight()

    liftFlight = lift
    let cardSize = NSSize(width: 124, height: 42)
    let from = NSPoint(x: startCenter.x - cardSize.width * 0.5, y: startCenter.y - cardSize.height * 0.5)
    let to = NSPoint(x: targetCenter.x - cardSize.width * 0.5, y: targetCenter.y - cardSize.height * 0.5)
    let dist = hypot(to.x - from.x, to.y - from.y)
    let peakBoost: CGFloat = (direction == .fromPet) ? min(115, max(54, dist * 0.30)) : min(128, max(58, dist * 0.26))
    let peakY = max(from.y, to.y) + peakBoost

    flightFrom = from
    flightTo = to
    flightControlY = 2.0 * peakY - 0.5 * (from.y + to.y)
    flightDirection = direction
    flightDuration = min(maxDuration, max(0.24, 0.23 + Double(dist) / 2800.0))
    flightStartTime = CACurrentMediaTime()
    flightOnArrived = onArrived

    let panel: NSPanel
    let view: _ClayBufferFlightCardView
    if let existing = flightPanel, let existingView = flightView {
      panel = existing
      view = existingView
    } else {
      let created = NSPanel(
        contentRect: NSRect(origin: from, size: cardSize),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
      )
      created.isFloatingPanel = true
      created.level = WindowLayerRole.flightFX.level
      created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      created.backgroundColor = .clear
      created.isOpaque = false
      created.hasShadow = false
      created.hidesOnDeactivate = false
      created.ignoresMouseEvents = true
      let v = _ClayBufferFlightCardView(frame: NSRect(origin: .zero, size: cardSize))
      v.wantsLayer = true
      created.contentView = v
      flightPanel = created
      flightView = v
      panel = created
      view = v
    }

    view.configure(item: item, theme: theme)
    view.layer?.transform = CATransform3DIdentity
    panel.alphaValue = 1.0
    panel.setFrameOrigin(from)
    panel.orderFrontRegardless()

    guard direction == .fromPet else { return }
    let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.stepFlight()
      }
    }
    timer.tolerance = 0.002
    RunLoop.main.add(timer, forMode: .common)
    flightTimer = timer
  }

  private func stepFlight() {
    guard let panel = flightPanel, let view = flightView else {
      cancelFlight()
      return
    }
    let elapsed = CACurrentMediaTime() - flightStartTime
    let rawU = CGFloat(max(0.0, min(1.0, elapsed / max(0.06, flightDuration))))
    let u = 1.0 - pow(1.0 - rawU, 2.5)
    let inv = 1.0 - u

    let dx = flightTo.x - flightFrom.x
    let dy = flightTo.y - flightFrom.y
    let dist = max(1.0, hypot(dx, dy))
    let perpX = -dy / dist
    let perpY = dx / dist
    let spiralEnv = -12.0 * rawU * (1.0 - rawU) * (1.0 - rawU)

    let x = flightFrom.x + dx * u + perpX * spiralEnv
    let y = inv * inv * flightFrom.y + 2.0 * inv * u * flightControlY + u * u * flightTo.y + perpY * spiralEnv
    panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))

    let scaleX: CGFloat
    let scaleY: CGFloat
    let angle: CGFloat
    let alpha: CGFloat
    // Short, independent outward burst. It never advances an incoming card.
    // Elastic mouth pop-out: compressed horizontally on exit, then springs open toward the Buffer panel!
    if rawU < 0.26 {
      let p = rawU / 0.26
      let ease = 1.0 - (1.0 - p) * (1.0 - p)
      scaleX = 0.22 + 0.94 * ease
      scaleY = 0.16 + 0.96 * ease
    } else {
      let s = 1.12 - 0.12 * ((rawU - 0.26) / 0.74)
      scaleX = s
      scaleY = s
    }
    let dirSign: CGFloat = (flightTo.x >= flightFrom.x) ? 1.0 : -1.0
    angle = dirSign * (1.0 - rawU) * (1.0 - rawU) * 0.78
    if rawU < 0.08 {
      alpha = 0.40 + 0.60 * (rawU / 0.08)
    } else if rawU > 0.88 {
      alpha = max(0.0, 1.0 - (rawU - 0.88) / 0.12)
    } else {
      alpha = 1.0
    }

    transformCard(panel, view, scaleX: scaleX, scaleY: scaleY, angle: angle, alpha: alpha)
    if rawU >= 1.0 {
      flightCompletions += 1
      liftFlight = nil
      let cb = flightOnArrived
      flightTimer?.invalidate()
      flightTimer = nil
      flightOnArrived = nil
      panel.orderOut(nil)
      cb?()
    }
  }

  private func transformCard(
    _ panel: NSPanel, _ view: NSView, scaleX: CGFloat, scaleY: CGFloat, angle: CGFloat, alpha: CGFloat
  ) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    view.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
    view.layer?.position = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
    var transform = CATransform3DIdentity
    transform = CATransform3DRotate(transform, angle, 0, 0, 1)
    transform = CATransform3DScale(transform, scaleX, scaleY, 1)
    view.layer?.transform = transform
    panel.alphaValue = alpha
    CATransaction.commit()
  }
  // MARK: - 2. External Input-Box Drop Landing FX (Click-Through, Zero Focus Steal)

  public func showExternalDropLandingFX(
    at screenPoint: NSPoint,
    targetAppName: String?,
    needsAccessibilityForText: Bool,
    theme: UIThemeManifest
  ) {
    lastExternalDropFXForTesting = ExternalDropFXRecord(
      screenPoint: screenPoint,
      targetAppName: targetAppName,
      needsAccessibilityForText: needsAccessibilityForText
    )

    let size = NSSize(width: 240, height: 112)
    let origin = NSPoint(
      x: round(screenPoint.x - size.width * 0.5),
      y: round(screenPoint.y - 38.0)
    )
    let panel = NSPanel(
      contentRect: NSRect(origin: origin, size: size),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.isFloatingPanel = true
    panel.level = WindowLayerRole.flightFX.level
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    panel.ignoresMouseEvents = true

    let label: String
    if needsAccessibilityForText {
      label = "图已落 · 正文待 ⌘V"
    } else if let name = targetAppName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
      label = "已落入 · \(String(name.prefix(12)))"
    } else {
      label = "稳稳送达"
    }

    let fxView = _ClayDropLandingFXView(frame: NSRect(origin: .zero, size: size), label: label, theme: theme)
    panel.contentView = fxView
    panel.orderFrontRegardless()
    landingFXPanels.append(panel)
    fxView.startAnimation()

    DispatchQueue.main.asyncAfter(deadline: .now() + 1.16) { [weak self, weak panel] in
      guard let panel else { return }
      panel.orderOut(nil)
      self?.landingFXPanels.removeAll { $0 === panel }
    }
  }

  // MARK: - 3. Floating Desk-Side Quick-Spit Card (When Workbench Is Closed)

  func presentQuickSpitCard(
    item: BufferItem,
    near petFrame: NSRect,
    themeController: ThemeController,
    onCopy: @escaping @MainActor (BufferItem) -> Void,
    onDragSwallowed: @escaping @MainActor (String) -> Void,
    deliveryContext: NativeBufferDeliveryContext,
    onOpenWorkbench: @escaping @MainActor () -> Void
  ) {
    dismissQuickSpitCard()
    quickSpitItemID = item.id

    let panel = _ClayQuickSpitPanel()
    quickSpitPanel = panel
    panel.present(
      item: item,
      near: petFrame,
      theme: themeController,
      onCopy: onCopy,
      onDragSwallowed: { [weak self] id in
        self?.dismissQuickSpitCard()
        onDragSwallowed(id)
      },
      deliveryContext: deliveryContext,
      onOpenWorkbench: { [weak self] in
        self?.dismissQuickSpitCard()
        onOpenWorkbench()
      },
      onDismiss: { [weak self] in
        self?.dismissQuickSpitCard()
      }
    )
  }

  func dismissQuickSpitCard(delivered itemID: String) {
    if quickSpitItemID == itemID { dismissQuickSpitCard() }
  }

  public func dismissQuickSpitCard() {
    quickSpitPanel?.dismiss()
    quickSpitPanel = nil
    quickSpitItemID = nil
  }
}

// MARK: - Mini Flying Clay Card View

@MainActor
private final class _ClayBufferFlightCardView: NSView {
  private var item: BufferItem?
  private var theme: UIThemeManifest = .fallbackMidnight
  private var thumb: NSImage?

  func configure(item: BufferItem, theme: UIThemeManifest) {
    self.item = item
    self.theme = theme
    thumb = nil
    let paths = item.attachments.flatMap { attachment in
      [attachment.thumbnailPath, attachment.kind == .image ? attachment.path : nil].compactMap { $0 }
    }
    if !paths.isEmpty {
      ConcurrentFrameDecodeScheduler.shared.schedule(priority: .nextSegment) { [weak self] in
        for path in paths {
          guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: 80
                ] as CFDictionary) else { continue }
          DispatchQueue.main.async { [weak self] in
            guard let self, self.item == item else { return }
            self.thumb = NSImage(cgImage: pixels, size: .zero)
            self.needsDisplay = true
          }
          break
        }
      }
    }
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    let isDark = (theme.appearanceMode == .dark)
    let pill = bounds.insetBy(dx: 5, dy: 5)
    let radius = CGFloat(max(6.0, theme.surfaceCornerRadius))
    let bg = ThemeColorParser.nsColor(hex: theme.windowBackgroundHex, alpha: 0.98)
    let wash = ThemeColorParser.nsColor(hex: theme.surfaceElevatedHex, alpha: theme.surfaceElevatedAlpha)
    let accent = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex)
    let ink = ThemeColorParser.nsColor(hex: theme.inkPrimaryHex)

    ctx.saveGState()
    ctx.setShadow(
      offset: CGSize(width: 0, height: -2),
      blur: 5,
      color: NSColor.black.withAlphaComponent(isDark ? 0.38 : 0.16).cgColor
    )
    let path = NSBezierPath(roundedRect: pill, xRadius: radius, yRadius: radius)
    bg.setFill()
    path.fill()
    ctx.restoreGState()

    wash.setFill()
    path.fill()

    accent.withAlphaComponent(isDark ? 0.72 : 0.80).setStroke()
    path.lineWidth = 1.2
    path.stroke()

    let textStartX: CGFloat
    if let thumb {
      let r = NSRect(x: pill.minX + 6, y: pill.midY - 11, width: 22, height: 22)
      ctx.saveGState()
      NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).addClip()
      thumb.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1.0)
      ctx.restoreGState()
      textStartX = r.maxX + 6
    } else {
      // Drawn warm-clay spark bolt mark
      let bx = pill.minX + 10
      let by = pill.midY
      let bolt = NSBezierPath()
      bolt.move(to: NSPoint(x: bx + 4.0, y: by + 6.0))
      bolt.line(to: NSPoint(x: bx - 1.2, y: by - 0.5))
      bolt.line(to: NSPoint(x: bx + 2.6, y: by - 0.5))
      bolt.line(to: NSPoint(x: bx + 1.4, y: by - 6.0))
      bolt.line(to: NSPoint(x: bx + 6.8, y: by + 0.8))
      bolt.line(to: NSPoint(x: bx + 3.0, y: by + 0.8))
      bolt.close()
      accent.setFill()
      bolt.fill()
      textStartX = bx + 12
    }

    let title: String
    if let item {
      let trimmed = item.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        title = String(trimmed.prefix(12))
      } else if let first = item.attachments.first {
        title = String(first.name.prefix(12))
      } else {
        title = "能量卡"
      }
    } else {
      title = "能量卡"
    }

    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
      .foregroundColor: ink,
    ]
    let w = max(24, pill.maxX - textStartX - 7)
    (title as NSString).draw(in: NSRect(x: textStartX, y: pill.midY - 7, width: w, height: 15), withAttributes: attrs)
  }
}

// MARK: - External Drop-Landing Clay FX View (Pure GPU CoreAnimation)

@MainActor
private final class _ClayDropLandingFXView: NSView {
  private let label: String
  private let theme: UIThemeManifest

  init(frame: NSRect, label: String, theme: UIThemeManifest) {
    self.label = label
    self.theme = theme
    super.init(frame: frame)
    wantsLayer = true
    layer?.backgroundColor = NSColor.clear.cgColor
    layer?.masksToBounds = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func startAnimation() {
    guard let root = layer else { return }
    let origin = CGPoint(x: bounds.midX, y: 38.0)
    let accent = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex).cgColor
    let softClay = ThemeColorParser.nsColor(hex: theme.stampMutedHex).cgColor
    let isDark = (theme.appearanceMode == .dark)

    // 1. Expanding matte-clay landing ripple ring
    let ring = CAShapeLayer()
    let d: CGFloat = 54
    ring.bounds = CGRect(x: 0, y: 0, width: d, height: d)
    ring.position = origin
    ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 2, dy: 2), transform: nil)
    ring.fillColor = nil
    ring.strokeColor = accent
    ring.lineWidth = 2.2
    ring.opacity = 0
    root.addSublayer(ring)

    let ringScale = CABasicAnimation(keyPath: "transform.scale")
    ringScale.fromValue = 0.28
    ringScale.toValue = 1.05
    let ringOpacity = CAKeyframeAnimation(keyPath: "opacity")
    ringOpacity.values = [0.0, 0.85, 0.36, 0.0]
    ringOpacity.keyTimes = [0.0, 0.14, 0.62, 1.0]
    let ringGroup = CAAnimationGroup()
    ringGroup.animations = [ringScale, ringOpacity]
    ringGroup.duration = 0.48
    ringGroup.timingFunction = CAMediaTimingFunction(name: .easeOut)
    ring.add(ringGroup, forKey: "drop.ring")

    // 2. Six radial matte-clay sparks fanning lightly from the input drop point
    for i in 0..<6 {
      let angle = CGFloat.pi * (0.14 + CGFloat(i) * 0.144)
      let dist: CGFloat = i.isMultiple(of: 2) ? 34 : 26
      let dot = CAShapeLayer()
      let sz: CGFloat = i.isMultiple(of: 2) ? 5.2 : 3.8
      dot.bounds = CGRect(x: 0, y: 0, width: sz, height: sz)
      dot.path = CGPath(ellipseIn: dot.bounds, transform: nil)
      dot.fillColor = i.isMultiple(of: 2) ? accent : softClay
      dot.position = origin
      dot.opacity = 0
      root.addSublayer(dot)

      let endPt = CGPoint(x: origin.x + cos(angle) * dist, y: origin.y + sin(angle) * dist)
      let move = CABasicAnimation(keyPath: "position")
      move.fromValue = NSValue(point: origin)
      move.toValue = NSValue(point: endPt)
      let sc = CABasicAnimation(keyPath: "transform.scale")
      sc.fromValue = 1.05
      sc.toValue = 0.35
      let op = CAKeyframeAnimation(keyPath: "opacity")
      op.values = [0.0, 0.92, 0.62, 0.0]
      op.keyTimes = [0.0, 0.16, 0.66, 1.0]
      let g = CAAnimationGroup()
      g.animations = [move, sc, op]
      g.duration = 0.46 + Double(i % 3) * 0.04
      g.timingFunction = CAMediaTimingFunction(name: .easeOut)
      dot.add(g, forKey: "drop.spark")
    }

    // 3. Restrained matte-clay confirmation pill floating gently above the cursor
    let pillView = _ClayDropBadgePillView(label: label, theme: theme, isDark: isDark)
    let pillSize = pillView.fittingSize
    pillView.frame = NSRect(
      x: round(origin.x - pillSize.width * 0.5),
      y: round(origin.y + 18.0),
      width: pillSize.width,
      height: pillSize.height
    )
    addSubview(pillView)

    if let pillLayer = pillView.layer {
      let startPos = CGPoint(x: pillView.frame.midX, y: pillView.frame.midY - 6)
      let endPos = CGPoint(x: pillView.frame.midX, y: pillView.frame.midY + 12)
      pillLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
      pillLayer.position = endPos
      pillLayer.opacity = 0

      let move = CAKeyframeAnimation(keyPath: "position")
      move.values = [
        NSValue(point: startPos),
        NSValue(point: CGPoint(x: endPos.x, y: pillView.frame.midY + 4)),
        NSValue(point: CGPoint(x: endPos.x, y: pillView.frame.midY + 6)),
        NSValue(point: endPos),
      ]
      move.keyTimes = [0.0, 0.18, 0.74, 1.0]

      let scale = CAKeyframeAnimation(keyPath: "transform.scale")
      scale.values = [0.86, 1.02, 1.0, 0.96]
      scale.keyTimes = [0.0, 0.18, 0.74, 1.0]

      let op = CAKeyframeAnimation(keyPath: "opacity")
      op.values = [0.0, 1.0, 1.0, 0.0]
      op.keyTimes = [0.0, 0.14, 0.74, 1.0]

      let group = CAAnimationGroup()
      group.animations = [move, scale, op]
      group.duration = 1.04
      group.timingFunction = CAMediaTimingFunction(name: .easeOut)
      group.fillMode = .forwards
      group.isRemovedOnCompletion = false
      pillLayer.add(group, forKey: "drop.pill")
    }
  }
}

@MainActor
private final class _ClayDropBadgePillView: NSView {
  private let label: String
  private let theme: UIThemeManifest
  private let isDark: Bool
  private let computedSize: NSSize

  init(label: String, theme: UIThemeManifest, isDark: Bool) {
    self.label = label
    self.theme = theme
    self.isDark = isDark
    let font = NSFont.systemFont(ofSize: 11.0, weight: .semibold)
    let textW = ceil((label as NSString).size(withAttributes: [.font: font]).width)
    self.computedSize = NSSize(width: min(220, max(84, textW + 34)), height: 26)
    super.init(frame: NSRect(origin: .zero, size: computedSize))
    wantsLayer = true
    layer?.backgroundColor = NSColor.clear.cgColor
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var fittingSize: NSSize { computedSize }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    let bg = ThemeColorParser.nsColor(hex: theme.bubbleBackgroundHex, alpha: 0.96)
    let border = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex, alpha: isDark ? 0.56 : 0.62)
    let ink = ThemeColorParser.nsColor(hex: theme.bubbleTextHex)
    let dartColor = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex)

    let pill = bounds.insetBy(dx: 1.5, dy: 1.5)
    let path = NSBezierPath(roundedRect: pill, xRadius: CGFloat(theme.surfaceCornerRadius), yRadius: CGFloat(theme.surfaceCornerRadius))
    ctx.saveGState()
    ctx.setShadow(
      offset: CGSize(width: 0, height: -1.5),
      blur: 4,
      color: NSColor.black.withAlphaComponent(isDark ? 0.42 : 0.16).cgColor
    )
    bg.setFill()
    path.fill()
    ctx.restoreGState()

    border.setStroke()
    path.lineWidth = 1.0
    path.stroke()

    // Tiny clay folded paper-dart stamp on the left
    let ox = pill.minX + 8.5
    let oy = pill.midY
    let dart = NSBezierPath()
    dart.move(to: NSPoint(x: ox, y: oy + 0.5))
    dart.line(to: NSPoint(x: ox + 10.5, y: oy + 5.0))
    dart.line(to: NSPoint(x: ox + 7.8, y: oy - 4.8))
    dart.line(to: NSPoint(x: ox + 5.0, y: oy - 1.0))
    dart.close()
    dartColor.withAlphaComponent(0.24).setFill()
    dart.fill()
    dartColor.setStroke()
    dart.lineWidth = 1.2
    dart.lineJoinStyle = .round
    dart.stroke()

    let font = NSFont.systemFont(ofSize: 11.0, weight: .semibold)
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: ink,
    ]
    let textRect = NSRect(x: pill.minX + 23.5, y: pill.midY - 7.5, width: pill.width - 31, height: 15)
    (label as NSString).draw(in: textRect, withAttributes: attrs)
  }
}

// MARK: - Floating Desk-Side Quick-Spit Panel (When Workbench Window Is Closed)

@MainActor
private final class _ClayQuickSpitPanel: NSPanel {
  private var autoHideTask: Task<Void, Never>?
  private var isHovered = false
  private var dismissHandler: (@MainActor () -> Void)?

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 276, height: 108),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    level = WindowLayerRole.flightFX.level
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    hidesOnDeactivate = false
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  func present(
    item: BufferItem,
    near petFrame: NSRect,
    theme: ThemeController,
    onCopy: @escaping @MainActor (BufferItem) -> Void,
    onDragSwallowed: @escaping @MainActor (String) -> Void,
    deliveryContext: NativeBufferDeliveryContext,
    onOpenWorkbench: @escaping @MainActor () -> Void,
    onDismiss: @escaping @MainActor () -> Void
  ) {
    dismissHandler = onDismiss
    appearance = theme.nsAppearance

    let root = _ClayQuickSpitCardContent(
      item: item,
      theme: theme,
      onHoverChanged: { [weak self] hovering in
        self?.handleHoverChanged(hovering)
      },
      onCopy: onCopy,
      onDragSwallowed: onDragSwallowed,
      deliveryContext: deliveryContext,
      onOpenWorkbench: onOpenWorkbench,
      onClose: onDismiss
    )
    let host = NSHostingView(rootView: root)
    host.safeAreaRegions = []
    host.wantsLayer = true
    host.layer?.backgroundColor = NSColor.clear.cgColor
    contentView = host

    let fitting = host.fittingSize
    let panelSize = NSSize(
      width: max(258, min(286, ceil(fitting.width))),
      height: max(88, min(142, ceil(fitting.height)))
    )
    let screen = NSScreen.screens.first(where: { $0.frame.intersects(petFrame) }) ?? NSScreen.main ?? NSScreen.screens.first
    let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
    let margin: CGFloat = 12
    let fitsLeft = (petFrame.minX - 8 - panelSize.width >= vf.minX + margin)
    let rawX = fitsLeft ? (petFrame.minX - 8 - panelSize.width) : (petFrame.maxX + 8)
    let x = round(max(vf.minX + margin, min(rawX, vf.maxX - panelSize.width - margin)))
    let y = round(max(vf.minY + margin, min(petFrame.minY + 18, vf.maxY - panelSize.height - margin)))

    setFrame(NSRect(x: x, y: y, width: panelSize.width, height: panelSize.height), display: true)
    alphaValue = 0.0
    orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.18
      ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
      animator().alphaValue = 1.0
    }
    scheduleAutoHide()
  }

  private func handleHoverChanged(_ hovering: Bool) {
    isHovered = hovering
    if hovering {
      autoHideTask?.cancel()
      autoHideTask = nil
    } else {
      scheduleAutoHide()
    }
  }

  private func scheduleAutoHide() {
    autoHideTask?.cancel()
    autoHideTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(6500)) } catch { return }
      guard let self, !self.isHovered, !DeliveryEngine.shared.isInternalDragSessionActive else { return }
      self.dismissHandler?()
    }
  }

  func dismiss() {
    autoHideTask?.cancel()
    autoHideTask = nil
    dismissHandler = nil
    orderOut(nil)
    contentView = nil
  }
}

@MainActor
private struct _ClayQuickSpitCardContent: View {
  let item: BufferItem
  @Bindable var theme: ThemeController
  let onHoverChanged: (Bool) -> Void
  let onCopy: (BufferItem) -> Void
  let onDragSwallowed: (String) -> Void
  let deliveryContext: NativeBufferDeliveryContext
  let onOpenWorkbench: () -> Void
  let onClose: () -> Void

  @State private var copied = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 5) {
        ClayChargeSparkIcon(theme: theme, active: true, size: 13)
        Text("刚吐出的能量卡")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.inkSecondary)
        Spacer(minLength: 4)
        Button(action: onOpenWorkbench) {
          Text("工作台")
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
              theme.activeWashSurface,
              in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
            )
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()

        Button(action: onClose) {
          Text("×")
            .font(ClayMetrics.fontBody)
            .foregroundStyle(theme.inkMuted)
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
      }

      HStack(alignment: .center, spacing: 8) {
        VStack(alignment: .leading, spacing: 2.5) {
          Text(previewTitle)
            .font(ClayMetrics.fontSettingCaption)
            .foregroundStyle(theme.inkPrimary)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(previewSubtitle)
            .font(ClayMetrics.fontTooltip)
            .foregroundStyle(theme.inkMuted)
            .lineLimit(1)
        }
        .allowsHitTesting(false)

        Button {
          onCopy(item)
          copied = true
          Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            copied = false
          }
        } label: {
          Group {
            if copied {
              Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.accentPrimary)
            } else {
              ClayCopySheetsIcon(theme: theme, size: 14)
            }
          }
          .frame(width: 26, height: 26)
          .background(
            theme.controlTrackSurface,
            in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
          )
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 7)
      .background {
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(theme.itemSurface)
          .allowsHitTesting(false)
      }
      .background {
        NativeBufferDragHandle(
          item: item,
          theme: theme.activeTheme,
          onDoubleClick: {
            onCopy(item)
            copied = true
          },
          onSwallowFromMenu: { onDragSwallowed(item.id) },
          onDragReorderMoved: { _, _ in },
          onDragReorderEnded: { _, _, _ in },
          onDropOnPet: { id in onDragSwallowed(id) },
          onDeliveredExternally: { _, _ in },
          deliveryContext: deliveryContext
        )
        .accessibilityHidden(true)
      }
    }
    .padding(10)
    .frame(width: 256, alignment: .leading)
    .background {
      ZStack {
        RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous)
          .fill(theme.windowBackground)
          .shadow(color: Color.black.opacity(theme.isDark ? 0.38 : 0.14), radius: 10, x: 0, y: 4)
        ClayPaperGrainOverlay(isDark: theme.isDark)
          .clipShape(RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous))
      }
    }
    .overlay(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous)
        .stroke(theme.accentPrimary.opacity(0.42), lineWidth: 1.0)
    )
    .padding(8)
    .ignoresSafeArea()
    .onHover(perform: onHoverChanged)
  }

  private var previewTitle: String {
    let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { return trimmed }
    return item.attachments.first?.name ?? "能量卡片"
  }

  private var previewSubtitle: String {
    if item.attachments.isEmpty {
      return "按住可直接拖进输入框投递"
    }
    return "含 \(item.attachments.count) 个附件 · 按住拖走即可投递"
  }
}
