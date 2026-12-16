import AppKit
import PetCore

/// Mood glyph subtly rendered inside a Thought Cloud so Naiwa's inner life reads at a glance.
public enum PetThoughtMood: String, Sendable, Equatable {
  case daydream
  case thinking
  case coding
  case music
  case cozy
  case laugh
  case hungry
  case curious
}

/// Visual expression style separating silent inner thoughts from direct spoken replies.
public enum PetBubbleStyle: Sendable, Equatable {
  case thought(mood: PetThoughtMood = .daydream)
  case speech
  case spark
}

/// Pure C¹-continuous smooth wave in `[-1, 1]` for organic cloud floating & dot breathing
/// (zero trig calls, exact Hermite smoothstep cadence).
private func smoothCloudWave(_ cycle: CGFloat) -> CGFloat {
  let frac = cycle - floor(cycle)
  let tri = (frac < 0.5) ? (frac * 2.0) : ((1.0 - frac) * 2.0)
  let eased = tri * tri * (3.0 - 2.0 * tri)
  return eased * 2.0 - 1.0
}

private func smoothPulse01(_ cycle: CGFloat) -> CGFloat {
  (smoothCloudWave(cycle) + 1.0) * 0.5
}

private func springPopScale(_ u: CGFloat, overshoot: CGFloat = 0.08) -> CGFloat {
  let t = max(0.0, min(1.0, u))
  if t < 0.62 {
    let k = t / 0.62
    let easeOut = 1.0 - (1.0 - k) * (1.0 - k) * (1.0 - k)
    return 0.66 + (0.34 + overshoot) * easeOut
  } else {
    let k = (t - 0.62) / 0.38
    let easeInOut = k * k * (3.0 - 2.0 * k)
    return (1.0 + overshoot) - overshoot * easeInOut
  }
}

/// Sculpted Retina vector view rendering organic Thought Clouds (with staggered blooming beads),
/// Curved Comic Speech Bubbles, and Energetic Micro-Spark Exclamations at 60Hz.
@MainActor
public final class PetThoughtBubbleView: NSView {
  private var batchingTypography = false
  private var typographyDirty = true
  private(set) var layoutRebuildCountForTesting = 0
  public var text: String = "" {
    didSet { if oldValue != text { invalidateTypography() } }
  }
  public var style: PetBubbleStyle = .thought(mood: .daydream) {
    didSet { if oldValue != style { invalidateTypography() } }
  }
  public var theme: UIThemeManifest = .fallbackMidnight {
    didSet { if oldValue != theme { invalidateTypography() } }
  }

  private func invalidateTypography() {
    typographyDirty = true
    guard !batchingTypography else { return }
    rebuildTypographyLayout()
    needsDisplay = true
  }

  private func applyTypography(text: String, style: PetBubbleStyle, theme: UIThemeManifest) {
    batchingTypography = true
    self.text = text
    self.style = style
    self.theme = theme
    batchingTypography = false
    if typographyDirty { rebuildTypographyLayout() }
  }

  /// When true, tail/thought beads originate from bottom-left (cloud leans right of Naiwa's head);
  /// flips to false automatically near the right screen edge!
  public var tailOnLeft: Bool = true {
    didSet {
      if tailOnLeft != oldValue { needsDisplay = true }
    }
  }

  public private(set) var preferredCanvasSize: NSSize = NSSize(width: 240, height: 108)
  private var measuredTextSize: NSSize = .zero
  private var attributedText: NSAttributedString = NSAttributedString()
  private var elapsed: TimeInterval = 0
  private var totalDuration: TimeInterval = 4.2
  private var morphElapsed: TimeInterval = 1.0
  private var holdRedrawAccum: TimeInterval = 0
  private var settledSteadyFrameDrawn: Bool = false
  private var cachedCloudRect: CGRect = .zero
  private var cachedCloudPath: CGPath? = nil

  private let maxTextWidth: CGFloat = 248
  private let cloudPadX: CGFloat = 22
  private let cloudPadY: CGFloat = 14
  private let tailReserveBottom: CGFloat = 36
  private let outerMargin: CGFloat = 18

  public override var isOpaque: Bool { false }

  public override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.backgroundColor = NSColor.clear.cgColor
  }

  required init?(coder: NSCoder) { nil }

  public func configure(
    text: String,
    style: PetBubbleStyle,
    theme: UIThemeManifest,
    duration: TimeInterval,
    tailOnLeft: Bool
  ) {
    applyTypography(text: text, style: style, theme: theme)
    self.totalDuration = max(1.2, duration)
    self.elapsed = 0
    self.morphElapsed = 1.0
    self.holdRedrawAccum = 0
    self.settledSteadyFrameDrawn = false
    self.cachedCloudRect = .zero
    self.cachedCloudPath = nil
    self.tailOnLeft = tailOnLeft
    needsDisplay = true
  }

  /// Seamlessly swaps thought text/mood inside an already-bloomed cloud with a gentle
  /// soft-clay morph pulse instead of tearing down and blinking the panel.
  public func morphInPlace(
    text: String,
    style: PetBubbleStyle,
    theme: UIThemeManifest,
    extendDuration: TimeInterval
  ) {
    applyTypography(text: text, style: style, theme: theme)
    self.elapsed = max(self.elapsed, 0.46)
    self.totalDuration = self.elapsed + max(1.6, extendDuration)
    self.morphElapsed = 0
    self.holdRedrawAccum = 0
    self.settledSteadyFrameDrawn = false
    self.cachedCloudRect = .zero
    self.cachedCloudPath = nil
    needsDisplay = true
  }

  public func advanceAnimation(dt: TimeInterval) -> Bool {
    elapsed += dt
    if morphElapsed < 0.34 {
      morphElapsed += dt
    }
    let remaining = totalDuration - elapsed
    let inIntro = (elapsed < 0.46)
    let inMorph = (morphElapsed < 0.34)
    let inExit = (remaining <= 0.48)
    if inIntro || inMorph || inExit {
      holdRedrawAccum = 0
      needsDisplay = true
    } else {
      switch style {
      case .thought(let mood):
        // Active thinking stream animates smoothly at 20Hz; calm daydream holds gently at 10Hz.
        let redrawInterval: TimeInterval = (mood == .thinking) ? 0.05 : 0.10
        holdRedrawAccum += dt
        if !settledSteadyFrameDrawn || holdRedrawAccum >= redrawInterval {
          settledSteadyFrameDrawn = true
          holdRedrawAccum = 0
          needsDisplay = true
        }
      case .speech, .spark:
        // Crisp static clay bubble during steady hold: draw ONE settled frame, then 0Hz CPU until exit fade!
        if !settledSteadyFrameDrawn {
          settledSteadyFrameDrawn = true
          needsDisplay = true
        }
      }
    }
    return elapsed < totalDuration
  }

  /// Sets exact playback timestamp (used by headless visual audit & unit tests).
  public func setAnimationTimeForPreview(_ time: TimeInterval, duration: TimeInterval = 4.5) {
    self.elapsed = time
    self.totalDuration = duration
    needsDisplay = true
  }

  private var showsLeadingGlyph: Bool {
    if case .thought = style { return true }
    return false
  }

  private var leadingGlyphReserve: CGFloat {
    showsLeadingGlyph ? 19.0 : 0.0
  }

  private func rebuildTypographyLayout() {
    typographyDirty = false
    layoutRebuildCountForTesting += 1
    let isDark = (theme.appearanceMode == .dark)
    let font: NSFont
    let ink: NSColor
    switch style {
    case .thought:
      let base = NSFont.systemFont(ofSize: 13.0, weight: .medium)
      font = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
      ink = isDark
        ? NSColor(calibratedRed: 0.94, green: 0.91, blue: 0.85, alpha: 0.96)
        : NSColor(calibratedRed: 0.25, green: 0.21, blue: 0.16, alpha: 0.94)
    case .speech:
      font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
      ink = isDark
        ? NSColor(calibratedRed: 0.98, green: 0.96, blue: 0.91, alpha: 1.0)
        : NSColor(calibratedRed: 0.17, green: 0.14, blue: 0.10, alpha: 1.0)
    case .spark:
      font = NSFont.systemFont(ofSize: 13.5, weight: .bold)
      ink = isDark
        ? NSColor(calibratedRed: 1.0, green: 0.95, blue: 0.84, alpha: 1.0)
        : NSColor(calibratedRed: 0.20, green: 0.14, blue: 0.07, alpha: 1.0)
    }

    let para = NSMutableParagraphStyle()
    para.lineBreakMode = .byWordWrapping
    para.lineSpacing = 2.6
    para.alignment = .left

    let attrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: ink,
      .paragraphStyle: para,
    ]
    let str = NSAttributedString(string: text, attributes: attrs)
    attributedText = str

    let availW = max(84, maxTextWidth - leadingGlyphReserve)
    let rawBounds = str.boundingRect(
      with: NSSize(width: availW, height: 120),
      options: [.usesLineFragmentOrigin, .usesFontLeading]
    )
    measuredTextSize = NSSize(
      width: ceil(max(28, min(availW, rawBounds.width + 2))),
      height: ceil(max(16, rawBounds.height + 1))
    )

    let bodyW: CGFloat
    let bodyH: CGFloat
    switch style {
    case .thought:
      bodyW = max(108, measuredTextSize.width + leadingGlyphReserve + cloudPadX * 2 + 6)
      bodyH = max(42, measuredTextSize.height + cloudPadY * 2 + 6)
    case .speech:
      bodyW = max(94, measuredTextSize.width + 30)
      bodyH = max(36, measuredTextSize.height + 20)
    case .spark:
      bodyW = max(86, measuredTextSize.width + 28)
      bodyH = max(34, measuredTextSize.height + 18)
    }

    let bottomSpace: CGFloat
    switch style {
    case .thought: bottomSpace = tailReserveBottom
    case .speech: bottomSpace = 24
    case .spark: bottomSpace = 24
    }

    preferredCanvasSize = NSSize(
      width: ceil(bodyW + outerMargin * 2),
      height: ceil(bodyH + bottomSpace + outerMargin + 12)
    )
  }

  public override func draw(_ dirtyRect: NSRect) {
    guard !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Exit dissolve over final 0.44s with gentle upward breath drift
    let fadeOutDur: TimeInterval = 0.44
    let remaining = max(0, totalDuration - elapsed)
    let exitT: CGFloat = (remaining < fadeOutDur) ? CGFloat(remaining / fadeOutDur) : 1.0
    let exitAlpha = exitT * exitT * (3.0 - 2.0 * exitT)
    let exitDriftY: CGFloat = (1.0 - exitAlpha) * 7.5
    if exitAlpha <= 0.01 { return }

    switch style {
    case .thought(let mood):
      drawThoughtCloud(mood: mood, exitAlpha: exitAlpha, exitDriftY: exitDriftY, in: ctx)
    case .speech:
      drawSpeechBubble(exitAlpha: exitAlpha, exitDriftY: exitDriftY, in: ctx)
    case .spark:
      drawSparkBubble(exitAlpha: exitAlpha, exitDriftY: exitDriftY, in: ctx)
    }
  }

  // MARK: - 1. Organic Sculpted Thought Cloud (`• ○ ☁` + Staggered Bloom + Living Float)

  private func drawThoughtCloud(
    mood: PetThoughtMood,
    exitAlpha: CGFloat,
    exitDriftY: CGFloat,
    in ctx: CGContext
  ) {
    let isDark = (theme.appearanceMode == .dark)
    let bodyW = max(108, measuredTextSize.width + leadingGlyphReserve + cloudPadX * 2 + 6)
    let bodyH = max(42, measuredTextSize.height + cloudPadY * 2 + 6)
    let cloudRect = CGRect(
      x: round((bounds.width - bodyW) * 0.5),
      y: tailReserveBottom + 2,
      width: bodyW,
      height: bodyH
    )

    // Ambient living float (pure Hermite wave, ~3.4s period)
    let cycle = CGFloat(elapsed / 3.4)
    let floatY = smoothCloudWave(cycle) * 2.4 + exitDriftY
    let breathScale = 1.0 + smoothCloudWave(cycle * 0.85 + 0.25) * 0.012

    // Colors: translucent frosted clay cloud (distinctly airier than solid speech!)
    let topFill = isDark
      ? NSColor(calibratedRed: 0.21, green: 0.19, blue: 0.17, alpha: 0.90)
      : NSColor(calibratedRed: 1.00, green: 0.99, blue: 0.96, alpha: 0.93)
    let bottomFill = isDark
      ? NSColor(calibratedRed: 0.14, green: 0.13, blue: 0.11, alpha: 0.88)
      : NSColor(calibratedRed: 0.97, green: 0.94, blue: 0.88, alpha: 0.91)
    let borderCol = isDark
      ? NSColor(calibratedRed: 0.92, green: 0.83, blue: 0.64, alpha: 0.34)
      : NSColor(calibratedRed: 0.78, green: 0.65, blue: 0.43, alpha: 0.42)
    let rimHighlight = isDark
      ? NSColor.white.withAlphaComponent(0.14)
      : NSColor.white.withAlphaComponent(0.88)
    let shadowCol = isDark
      ? NSColor.black.withAlphaComponent(0.42)
      : NSColor(calibratedRed: 0.32, green: 0.24, blue: 0.12, alpha: 0.16)

    // 1. Three staggered blooming trailing thought beads (`•` -> `○` -> `o`) rising from Naiwa's head!
    let anchorBaseX = tailOnLeft ? (cloudRect.minX + 20) : (cloudRect.maxX - 20)
    let dirX: CGFloat = tailOnLeft ? 1.0 : -1.0
    let beads: [(dx: CGFloat, y: CGFloat, rx: CGFloat, ry: CGFloat, delay: TimeInterval, lag: CGFloat)] = [
      (-10 * dirX, 7.5,  3.2, 2.9, 0.00, 0.32),
      (-1  * dirX, 16.5, 4.8, 4.2, 0.07, 0.20),
      (11  * dirX, 26.5, 6.7, 5.6, 0.13, 0.10),
    ]

    for b in beads {
      let localT = max(0.0, elapsed - b.delay)
      let popU = CGFloat(min(1.0, localT / 0.20))
      if popU <= 0.01 { continue }
      let sc = springPopScale(popU, overshoot: 0.16)
      let beadAlpha = min(1.0, popU * 1.5) * exitAlpha
      let lagFloat = smoothCloudWave(cycle - b.lag) * 1.6 + exitDriftY * 0.7
      let cx = anchorBaseX + b.dx
      let cy = b.y + lagFloat

      ctx.saveGState()
      ctx.setAlpha(beadAlpha)
      ctx.translateBy(x: cx, y: cy)
      ctx.scaleBy(x: sc, y: sc)
      let ovalRect = CGRect(x: -b.rx, y: -b.ry, width: b.rx * 2, height: b.ry * 2)
      let ovalPath = CGPath(ellipseIn: ovalRect, transform: nil)
      ctx.saveGState()
      ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 4.5, color: shadowCol.cgColor)
      ctx.addPath(ovalPath)
      ctx.setFillColor(topFill.cgColor)
      ctx.fillPath()
      ctx.restoreGState()

      ctx.addPath(ovalPath)
      ctx.setStrokeColor(borderCol.cgColor)
      ctx.setLineWidth(1.0)
      ctx.strokePath()
      ctx.restoreGState()
    }

    // 2. Main sculpted scalloped cloud body (blooms right after bead 3!)
    let cloudLocalT = max(0.0, elapsed - 0.14)
    let cloudPopU = CGFloat(min(1.0, cloudLocalT / 0.26))
    if cloudPopU <= 0.01 { return }
    let morphPulse: CGFloat
    if morphElapsed < 0.30 {
      let mu = CGFloat(morphElapsed / 0.30)
      let bell = mu * (1.0 - mu) * 4.0 // smooth 0 -> 1 -> 0 arch
      morphPulse = 1.0 + bell * 0.048
    } else {
      morphPulse = 1.0
    }
    let cloudScale = springPopScale(cloudPopU, overshoot: 0.065) * breathScale * morphPulse
    let cloudAlpha = min(1.0, cloudPopU * 1.45) * exitAlpha
    let textMorphAlpha: CGFloat = (morphElapsed < 0.18)
      ? max(0.25, CGFloat(morphElapsed / 0.18))
      : 1.0

    let cloudPath: CGPath
    if let cached = cachedCloudPath, cachedCloudRect == cloudRect {
      cloudPath = cached
    } else {
      let built = Self.makeSculptedCloudPath(in: cloudRect)
      cachedCloudRect = cloudRect
      cachedCloudPath = built
      cloudPath = built
    }

    ctx.saveGState()
    ctx.setAlpha(cloudAlpha)
    let pivotX = tailOnLeft ? (cloudRect.minX + 24) : (cloudRect.maxX - 24)
    let pivotY = cloudRect.minY + 4
    ctx.translateBy(x: pivotX, y: pivotY + floatY)
    ctx.scaleBy(x: cloudScale, y: cloudScale)
    ctx.translateBy(x: -pivotX, y: -pivotY)

    // Soft ambient shadow cast by cloud silhouette
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -3.5), blur: 10.0, color: shadowCol.cgColor)
    ctx.addPath(cloudPath)
    ctx.setFillColor(topFill.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Warm translucent vertical clay-mist gradient fill
    ctx.saveGState()
    ctx.addPath(cloudPath)
    ctx.clip()
    if let grad = CGGradient(
      colorsSpace: CGColorSpaceCreateDeviceRGB(),
      colors: [topFill.cgColor, bottomFill.cgColor] as CFArray,
      locations: [0.0, 1.0]
    ) {
      ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: cloudRect.midX, y: cloudRect.maxY + 8),
        end: CGPoint(x: cloudRect.midX, y: cloudRect.minY - 6),
        options: []
      )
    }
    // Delicate inner top sheen for sculpted ceramic softness
    ctx.addPath(cloudPath)
    ctx.translateBy(x: 0, y: -1.4)
    ctx.setStrokeColor(rimHighlight.cgColor)
    ctx.setLineWidth(1.6)
    ctx.strokePath()
    ctx.restoreGState()

    // Crisp hairline cloud contour
    ctx.addPath(cloudPath)
    ctx.setStrokeColor(borderCol.cgColor)
    ctx.setLineWidth(1.1)
    ctx.strokePath()

    // Leading animated mood glyph + expressive wrapped thought text
    let contentW = leadingGlyphReserve + measuredTextSize.width
    let startX = round(cloudRect.midX - contentW * 0.5)
    let textY = round(cloudRect.midY - measuredTextSize.height * 0.5)

    drawThoughtMoodGlyph(
      mood,
      center: CGPoint(x: startX + 6.5, y: cloudRect.midY),
      phase: CGFloat(elapsed),
      isDark: isDark,
      in: ctx
    )

    ctx.saveGState()
    ctx.setAlpha(cloudAlpha * textMorphAlpha)
    let textRect = NSRect(
      x: startX + leadingGlyphReserve,
      y: textY,
      width: measuredTextSize.width,
      height: measuredTextSize.height
    )
    attributedText.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
    ctx.restoreGState()
    ctx.restoreGState()
  }

  /// Constructs a SINGLE seamless scalloped billowy cloud path around `rect`
  /// (never a flat rectangle card — organic alternating puffs along all 4 sides!).
  public static func makeSculptedCloudPath(in rect: CGRect) -> CGPath {
    let p = CGMutablePath()
    let x0 = rect.minX
    let x1 = rect.maxX
    let y0 = rect.minY
    let y1 = rect.maxY
    let w = rect.width
    let h = rect.height

    let topPuffs = max(3, min(5, Int(round(w / 52.0))))
    let botPuffs = max(3, min(5, Int(round(w / 56.0))))
    let insetX: CGFloat = 10.0
    let insetY: CGFloat = 7.0

    // Start at bottom-left shoulder
    let bl = CGPoint(x: x0 + insetX, y: y0 + insetY * 0.45)
    let tl = CGPoint(x: x0 + insetX, y: y1 - insetY * 0.45)
    let tr = CGPoint(x: x1 - insetX, y: y1 - insetY * 0.45)
    let br = CGPoint(x: x1 - insetX, y: y0 + insetY * 0.45)

    p.move(to: bl)

    // Left billowy side (2 soft puffs)
    let leftMid = CGPoint(x: x0 - 2.0, y: rect.midY)
    p.addCurve(
      to: leftMid,
      control1: CGPoint(x: x0 - 7.5, y: y0 + h * 0.14),
      control2: CGPoint(x: x0 - 8.5, y: y0 + h * 0.40)
    )
    p.addCurve(
      to: tl,
      control1: CGPoint(x: x0 - 8.5, y: y0 + h * 0.62),
      control2: CGPoint(x: x0 - 6.5, y: y1 - h * 0.08)
    )

    // Top billowing scallops (symmetrically plump puffs, slightly loftier in center for storybook cloud charm!)
    let topSpan = tr.x - tl.x
    for i in 0..<topPuffs {
      let sx = tl.x + topSpan * CGFloat(i) / CGFloat(topPuffs)
      let ex = tl.x + topSpan * CGFloat(i + 1) / CGFloat(topPuffs)
      let centerWeight = 1.0 - abs(CGFloat(i) + 0.5 - CGFloat(topPuffs) * 0.5) / max(1.0, CGFloat(topPuffs) * 0.65)
      let lift: CGFloat = 9.5 + centerWeight * 5.8 + (i % 2 == 0 ? 1.5 : -0.5)
      let segW = ex - sx
      p.addCurve(
        to: CGPoint(x: ex, y: tl.y),
        control1: CGPoint(x: sx + segW * 0.12, y: tl.y + lift),
        control2: CGPoint(x: ex - segW * 0.12, y: tl.y + lift)
      )
    }

    // Right billowy side (2 soft puffs)
    let rightMid = CGPoint(x: x1 + 2.0, y: rect.midY)
    p.addCurve(
      to: rightMid,
      control1: CGPoint(x: x1 + 7.5, y: y1 - h * 0.12),
      control2: CGPoint(x: x1 + 8.5, y: y0 + h * 0.62)
    )
    p.addCurve(
      to: br,
      control1: CGPoint(x: x1 + 8.5, y: y0 + h * 0.38),
      control2: CGPoint(x: x1 + 6.5, y: y0 + h * 0.12)
    )

    // Bottom soft cloud pillows
    let botSpan = br.x - bl.x
    for i in 0..<botPuffs {
      let sx = br.x - botSpan * CGFloat(i) / CGFloat(botPuffs)
      let ex = br.x - botSpan * CGFloat(i + 1) / CGFloat(botPuffs)
      let dip: CGFloat = 6.2 + (i % 2 == 1 ? 2.2 : 0.4)
      let segW = sx - ex
      p.addCurve(
        to: CGPoint(x: ex, y: bl.y),
        control1: CGPoint(x: sx - segW * 0.14, y: bl.y - dip),
        control2: CGPoint(x: ex + segW * 0.14, y: bl.y - dip)
      )
    }

    p.closeSubpath()
    return p
  }

  private func drawThoughtMoodGlyph(
    _ mood: PetThoughtMood,
    center: CGPoint,
    phase: CGFloat,
    isDark: Bool,
    in ctx: CGContext
  ) {
    ctx.saveGState()
    switch mood {
    case .thinking:
      // Expressive fast-rippling 3 amber beads + tiny bouncing top spark showing active brain wheels!
      let dotColor = isDark
        ? NSColor(calibratedRed: 0.96, green: 0.78, blue: 0.34, alpha: 1.0)
        : NSColor(calibratedRed: 0.84, green: 0.56, blue: 0.14, alpha: 1.0)
      for i in 0..<3 {
        let p = smoothPulse01(phase * 1.45 - CGFloat(i) * 0.26)
        let r: CGFloat = 1.5 + p * 0.95
        let dy = (p - 0.5) * 3.4 - 0.4
        let dx = CGFloat(i - 1) * 4.5
        ctx.setFillColor(dotColor.withAlphaComponent(0.42 + p * 0.58).cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x + dx - r, y: center.y + dy - r, width: r * 2, height: r * 2))
      }
      let sparkP = smoothPulse01(phase * 1.9 + 0.3)
      let sr: CGFloat = 0.85 + sparkP * 0.55
      ctx.setFillColor(dotColor.withAlphaComponent(0.35 + sparkP * 0.65).cgColor)
      ctx.fillEllipse(in: CGRect(x: center.x + 3.2 - sr, y: center.y + 4.4 + sparkP * 1.2 - sr, width: sr * 2, height: sr * 2))

    case .daydream:
      // Three gently breathing dots rippling left-to-right like active thinking!
      let dotColor = isDark
        ? NSColor(calibratedRed: 0.92, green: 0.74, blue: 0.36, alpha: 1.0)
        : NSColor(calibratedRed: 0.80, green: 0.56, blue: 0.16, alpha: 1.0)
      for i in 0..<3 {
        let p = smoothPulse01(phase * 0.75 - CGFloat(i) * 0.22)
        let r: CGFloat = 1.45 + p * 0.75
        let dy = (p - 0.5) * 2.2
        let dx = CGFloat(i - 1) * 4.4
        ctx.setFillColor(dotColor.withAlphaComponent(0.45 + p * 0.55).cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x + dx - r, y: center.y + dy - r, width: r * 2, height: r * 2))
      }

    case .coding:
      // Tiny animated olive-green `< >` focus spark
      let col = isDark
        ? NSColor(calibratedRed: 0.58, green: 0.84, blue: 0.46, alpha: 0.95)
        : NSColor(calibratedRed: 0.34, green: 0.58, blue: 0.22, alpha: 0.95)
      let p = smoothPulse01(phase * 0.65)
      ctx.setStrokeColor(col.withAlphaComponent(0.68 + p * 0.32).cgColor)
      ctx.setLineWidth(1.5)
      let cx = center.x
      let cy = center.y
      ctx.move(to: CGPoint(x: cx - 1.5, y: cy + 3.4))
      ctx.addLine(to: CGPoint(x: cx - 4.8, y: cy))
      ctx.addLine(to: CGPoint(x: cx - 1.5, y: cy - 3.4))
      ctx.move(to: CGPoint(x: cx + 1.5, y: cy + 3.4))
      ctx.addLine(to: CGPoint(x: cx + 4.8, y: cy))
      ctx.addLine(to: CGPoint(x: cx + 1.5, y: cy - 3.4))
      ctx.strokePath()

    case .music:
      // Bouncy rain-blue eighth note swaying gently!
      let col = isDark
        ? NSColor(calibratedRed: 0.44, green: 0.76, blue: 0.98, alpha: 1.0)
        : NSColor(calibratedRed: 0.20, green: 0.54, blue: 0.88, alpha: 1.0)
      let bob = smoothCloudWave(phase * 1.15) * 1.5
      let cx = center.x
      let cy = center.y + bob
      ctx.setFillColor(col.cgColor)
      ctx.fillEllipse(in: CGRect(x: cx - 4.2, y: cy - 4.6, width: 4.6, height: 3.6))
      ctx.setStrokeColor(col.cgColor)
      ctx.setLineWidth(1.55)
      ctx.move(to: CGPoint(x: cx - 0.2, y: cy - 3.0))
      ctx.addLine(to: CGPoint(x: cx - 0.2, y: cy + 4.6))
      ctx.addQuadCurve(to: CGPoint(x: cx + 4.4, y: cy + 2.4), control: CGPoint(x: cx + 2.6, y: cy + 5.2))
      ctx.strokePath()

    case .cozy:
      // Gently pulsing coral heart
      let col = NSColor(calibratedRed: 0.94, green: 0.43, blue: 0.38, alpha: 0.95)
      let sc: CGFloat = 0.90 + smoothPulse01(phase * 0.9) * 0.22
      ctx.translateBy(x: center.x, y: center.y)
      ctx.scaleBy(x: sc, y: sc)
      let h = CGMutablePath()
      h.move(to: CGPoint(x: 0, y: -4.2))
      h.addCurve(to: CGPoint(x: -5.2, y: 1.0), control1: CGPoint(x: -3.4, y: -2.2), control2: CGPoint(x: -5.2, y: -0.6))
      h.addCurve(to: CGPoint(x: 0, y: 1.8), control1: CGPoint(x: -5.2, y: 3.9), control2: CGPoint(x: -1.1, y: 4.1))
      h.addCurve(to: CGPoint(x: 5.2, y: 1.0), control1: CGPoint(x: 1.1, y: 4.1), control2: CGPoint(x: 5.2, y: 3.9))
      h.addCurve(to: CGPoint(x: 0, y: -4.2), control1: CGPoint(x: 5.2, y: -0.6), control2: CGPoint(x: 3.4, y: -2.2))
      h.closeSubpath()
      ctx.addPath(h)
      ctx.setFillColor(col.cgColor)
      ctx.fillPath()

    case .laugh:
      // Joyful pulsing 4-point amber star sparkle
      let col = NSColor(calibratedRed: 0.95, green: 0.63, blue: 0.15, alpha: 1.0)
      let sc: CGFloat = 0.85 + smoothPulse01(phase * 1.4) * 0.28
      ctx.translateBy(x: center.x, y: center.y)
      ctx.scaleBy(x: sc, y: sc)
      let s = CGMutablePath()
      s.move(to: CGPoint(x: 0, y: 5.4))
      s.addQuadCurve(to: CGPoint(x: 5.4, y: 0), control: CGPoint(x: 1.3, y: 1.3))
      s.addQuadCurve(to: CGPoint(x: 0, y: -5.4), control: CGPoint(x: 1.3, y: -1.3))
      s.addQuadCurve(to: CGPoint(x: -5.4, y: 0), control: CGPoint(x: -1.3, y: -1.3))
      s.addQuadCurve(to: CGPoint(x: 0, y: 5.4), control: CGPoint(x: -1.3, y: 1.3))
      s.closeSubpath()
      ctx.addPath(s)
      ctx.setFillColor(col.cgColor)
      ctx.fillPath()

    case .hungry:
      // Cute warm biscuit circle with 3 tiny crumb dots
      let col = NSColor(calibratedRed: 0.87, green: 0.62, blue: 0.28, alpha: 0.96)
      let bob = smoothCloudWave(phase * 0.9) * 1.1
      let cx = center.x
      let cy = center.y + bob
      ctx.setFillColor(col.cgColor)
      ctx.fillEllipse(in: CGRect(x: cx - 4.6, y: cy - 4.6, width: 9.2, height: 9.2))
      ctx.setFillColor(NSColor(calibratedRed: 0.38, green: 0.23, blue: 0.10, alpha: 0.85).cgColor)
      for (dx, dy) in [(-1.8, 1.4), (1.7, 0.8), (-0.2, -1.9)] as [(CGFloat, CGFloat)] {
        ctx.fillEllipse(in: CGRect(x: cx + dx - 0.9, y: cy + dy - 0.9, width: 1.8, height: 1.8))
      }

    case .curious:
      // Tiny playful tilted sparkle dot + arc
      let col = isDark
        ? NSColor(calibratedRed: 0.96, green: 0.78, blue: 0.34, alpha: 1.0)
        : NSColor(calibratedRed: 0.84, green: 0.54, blue: 0.12, alpha: 1.0)
      let p = smoothPulse01(phase * 1.1)
      let cx = center.x
      let cy = center.y + (p - 0.5) * 1.6
      ctx.setStrokeColor(col.cgColor)
      ctx.setLineWidth(1.65)
      ctx.move(to: CGPoint(x: cx - 2.4, y: cy + 2.4))
      ctx.addCurve(to: CGPoint(x: cx + 0.1, y: cy - 0.8), control1: CGPoint(x: cx - 2.2, y: cy + 5.6), control2: CGPoint(x: cx + 3.6, y: cy + 4.4))
      ctx.strokePath()
      ctx.setFillColor(col.cgColor)
      ctx.fillEllipse(in: CGRect(x: cx - 1.1, y: cy - 4.6, width: 2.2, height: 2.2))
    }
    ctx.restoreGState()
  }

  // MARK: - 2. Organic Curved Speech Bubble (Direct Reply / Chat)

  private func drawSpeechBubble(
    exitAlpha: CGFloat,
    exitDriftY: CGFloat,
    in ctx: CGContext
  ) {
    let isDark = (theme.appearanceMode == .dark)
    let bodyW = max(94, measuredTextSize.width + 30)
    let bodyH = max(36, measuredTextSize.height + 20)
    let rect = CGRect(
      x: round((bounds.width - bodyW) * 0.5),
      y: 24,
      width: bodyW,
      height: bodyH
    )

    let popU = CGFloat(min(1.0, elapsed / 0.22))
    let sc = springPopScale(popU, overshoot: 0.085)
    let alpha = min(1.0, popU * 1.8) * exitAlpha
    let floatY = smoothCloudWave(CGFloat(elapsed / 4.0)) * 1.1 + exitDriftY

    let fillTop = isDark
      ? NSColor(calibratedRed: 0.22, green: 0.19, blue: 0.16, alpha: 0.96)
      : NSColor(calibratedRed: 1.00, green: 0.985, blue: 0.95, alpha: 0.98)
    let fillBot = isDark
      ? NSColor(calibratedRed: 0.17, green: 0.15, blue: 0.12, alpha: 0.96)
      : NSColor(calibratedRed: 0.985, green: 0.955, blue: 0.89, alpha: 0.98)
    let borderCol = isDark
      ? NSColor(calibratedRed: 0.91, green: 0.72, blue: 0.34, alpha: 0.55)
      : NSColor(calibratedRed: 0.84, green: 0.62, blue: 0.22, alpha: 0.62)
    let shadowCol = isDark
      ? NSColor.black.withAlphaComponent(0.46)
      : NSColor(calibratedRed: 0.30, green: 0.21, blue: 0.08, alpha: 0.18)

    let path = Self.makeCurvedSpeechPath(in: rect, tailOnLeft: tailOnLeft)
    let pivotX = tailOnLeft ? (rect.minX + 18) : (rect.maxX - 18)
    let pivotY = rect.minY - 8

    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.translateBy(x: pivotX, y: pivotY + floatY)
    ctx.scaleBy(x: sc, y: sc)
    ctx.translateBy(x: -pivotX, y: -pivotY)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -3.0), blur: 9.0, color: shadowCol.cgColor)
    ctx.addPath(path)
    ctx.setFillColor(fillTop.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    if let grad = CGGradient(
      colorsSpace: CGColorSpaceCreateDeviceRGB(),
      colors: [fillTop.cgColor, fillBot.cgColor] as CFArray,
      locations: [0.0, 1.0]
    ) {
      ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: rect.midX, y: rect.maxY + 4),
        end: CGPoint(x: rect.midX, y: rect.minY - 12),
        options: []
      )
    }
    ctx.restoreGState()

    ctx.addPath(path)
    ctx.setStrokeColor(borderCol.cgColor)
    ctx.setLineWidth(1.25)
    ctx.strokePath()

    let textRect = NSRect(
      x: round(rect.midX - measuredTextSize.width * 0.5),
      y: round(rect.midY - measuredTextSize.height * 0.5),
      width: measuredTextSize.width,
      height: measuredTextSize.height
    )
    attributedText.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
    ctx.restoreGState()
  }

  /// Single continuous plump pillow-shaped speech bubble with a graceful curved comic tail!
  public static func makeCurvedSpeechPath(in rect: CGRect, tailOnLeft: Bool) -> CGPath {
    let p = CGMutablePath()
    let r = min(17.5, rect.height * 0.46)
    let x0 = rect.minX
    let x1 = rect.maxX
    let y0 = rect.minY
    let y1 = rect.maxY
    let bow: CGFloat = 2.2 // Subtle organic pillow curvature so it never feels like a stiff box!

    let tailStart: CGFloat = tailOnLeft ? (x0 + r + 4) : (x1 - r - 18)
    let tailEnd: CGFloat = tailStart + 14
    let tailTip = CGPoint(x: tailOnLeft ? (tailStart - 8) : (tailEnd + 8), y: y0 - 11.5)

    p.move(to: CGPoint(x: x0 + r, y: y1))
    // Top softly pillowed edge
    p.addQuadCurve(to: CGPoint(x: x1 - r, y: y1), control: CGPoint(x: rect.midX, y: y1 + bow))
    // Top-right corner
    p.addQuadCurve(to: CGPoint(x: x1, y: y1 - r), control: CGPoint(x: x1, y: y1))
    // Right softly pillowed edge
    p.addQuadCurve(to: CGPoint(x: x1, y: y0 + r), control: CGPoint(x: x1 + bow, y: rect.midY))
    // Bottom-right corner
    p.addQuadCurve(to: CGPoint(x: x1 - r, y: y0), control: CGPoint(x: x1, y: y0))
    // Bottom edge -> curved tail -> bottom-left corner
    p.addLine(to: CGPoint(x: tailEnd, y: y0))
    if tailOnLeft {
      p.addQuadCurve(to: tailTip, control: CGPoint(x: tailEnd - 4, y: y0 - 8.5))
      p.addQuadCurve(to: CGPoint(x: tailStart, y: y0), control: CGPoint(x: tailStart - 1, y: y0 - 5.5))
    } else {
      p.addQuadCurve(to: tailTip, control: CGPoint(x: tailEnd + 1, y: y0 - 5.5))
      p.addQuadCurve(to: CGPoint(x: tailStart, y: y0), control: CGPoint(x: tailStart + 4, y: y0 - 8.5))
    }
    p.addLine(to: CGPoint(x: x0 + r, y: y0))
    p.addQuadCurve(to: CGPoint(x: x0, y: y0 + r), control: CGPoint(x: x0, y: y0))
    // Left softly pillowed edge
    p.addQuadCurve(to: CGPoint(x: x0, y: y1 - r), control: CGPoint(x: x0 - bow, y: rect.midY))
    p.addQuadCurve(to: CGPoint(x: x0 + r, y: y1), control: CGPoint(x: x0, y: y1))
    p.closeSubpath()
    return p
  }

  // MARK: - 3. Energetic Micro-Spark Exclaim Bubble (Startle / Laugh Burst / Poke)

  private func drawSparkBubble(
    exitAlpha: CGFloat,
    exitDriftY: CGFloat,
    in ctx: CGContext
  ) {
    let isDark = (theme.appearanceMode == .dark)
    let bodyW = max(86, measuredTextSize.width + 28)
    let bodyH = max(34, measuredTextSize.height + 18)
    let rect = CGRect(
      x: round((bounds.width - bodyW) * 0.5),
      y: 24,
      width: bodyW,
      height: bodyH
    )

    let popU = CGFloat(min(1.0, elapsed / 0.16))
    let sc = springPopScale(popU, overshoot: 0.14)
    let alpha = min(1.0, popU * 2.2) * exitAlpha
    let tiltRad: CGFloat = (tailOnLeft ? 0.032 : -0.032) * (1.0 - min(1.0, CGFloat(elapsed) * 0.15))

    let fillCol = isDark
      ? NSColor(calibratedRed: 0.25, green: 0.20, blue: 0.13, alpha: 0.96)
      : NSColor(calibratedRed: 1.00, green: 0.965, blue: 0.87, alpha: 0.98)
    let borderCol = NSColor(calibratedRed: 0.93, green: 0.58, blue: 0.18, alpha: 0.85)
    let shadowCol = isDark
      ? NSColor.black.withAlphaComponent(0.45)
      : NSColor(calibratedRed: 0.36, green: 0.22, blue: 0.04, alpha: 0.20)

    let path = Self.makeCurvedSpeechPath(in: rect, tailOnLeft: tailOnLeft)
    let pivotX = rect.midX
    let pivotY = rect.midY

    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.translateBy(x: pivotX, y: pivotY + exitDriftY)
    ctx.rotate(by: tiltRad)
    ctx.scaleBy(x: sc, y: sc)
    ctx.translateBy(x: -pivotX, y: -pivotY)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -2.5), blur: 8.0, color: shadowCol.cgColor)
    ctx.addPath(path)
    ctx.setFillColor(fillCol.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.addPath(path)
    ctx.setStrokeColor(borderCol.cgColor)
    ctx.setLineWidth(1.5)
    ctx.strokePath()

    // Two crisp playful energy ticks right outside top corner!
    let tickX = tailOnLeft ? (rect.maxX + 3) : (rect.minX - 3)
    let dir: CGFloat = tailOnLeft ? 1.0 : -1.0
    ctx.setStrokeColor(borderCol.cgColor)
    ctx.setLineWidth(1.6)
    ctx.move(to: CGPoint(x: tickX, y: rect.maxY - 2))
    ctx.addLine(to: CGPoint(x: tickX + 5.5 * dir, y: rect.maxY + 3.5))
    ctx.move(to: CGPoint(x: tickX + 2 * dir, y: rect.maxY - 9))
    ctx.addLine(to: CGPoint(x: tickX + 7.5 * dir, y: rect.maxY - 7))
    ctx.strokePath()

    let textRect = NSRect(
      x: round(rect.midX - measuredTextSize.width * 0.5),
      y: round(rect.midY - measuredTextSize.height * 0.5),
      width: measuredTextSize.width,
      height: measuredTextSize.height
    )
    attributedText.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
    ctx.restoreGState()
  }
}

/// Dedicated non-activating transparent floating overlay window for Thought Clouds & Speech Bubbles.
/// Follows Adult Naiwa at 60Hz cleanly above the crown without ever degrading `LayeredPetView`'s GPU path!
@MainActor
public final class PetThoughtBubblePanel: NSPanel {
  public let bubbleView = PetThoughtBubbleView(frame: NSRect(x: 0, y: 0, width: 240, height: 112))
  private var animTimer: Timer?
  private var lastTickTime: CFTimeInterval = 0
  private var lastAnchorFrame: NSRect = .zero
  private var cachedScreen: (frame: NSRect, visible: NSRect)?
  private var lastCrownLocalY: CGFloat = 144
  public private(set) var isShowingBubble: Bool = false

  public init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 240, height: 112),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    level = WindowLayerRole.thoughtBubble.level
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    hidesOnDeactivate = false
    ignoresMouseEvents = true
    contentView = bubbleView
    NotificationCenter.default.addObserver(self, selector: #selector(invalidateScreen(_:)),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }

  public override var canBecomeKey: Bool { false }
  public override var canBecomeMain: Bool { false }

  public func show(
    text: String,
    style: PetBubbleStyle,
    theme: UIThemeManifest,
    duration: TimeInterval,
    petScreenFrame: NSRect,
    crownLocalY: CGFloat,
    preferredTailOnLeft: Bool? = nil
  ) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      dismiss()
      return
    }
    lastAnchorFrame = petScreenFrame
    lastCrownLocalY = crownLocalY
    let tailOnLeft = chooseTailSide(for: petScreenFrame, preferredTailOnLeft: preferredTailOnLeft)
    bubbleView.configure(
      text: trimmed,
      style: style,
      theme: theme,
      duration: duration,
      tailOnLeft: tailOnLeft
    )
    let sz = bubbleView.preferredCanvasSize
    bubbleView.frame = NSRect(origin: .zero, size: sz)
    reposition(for: petScreenFrame, crownLocalY: crownLocalY, size: sz)

    isShowingBubble = true
    orderFrontRegardless()
    startAnimationTimerIfNeeded()
  }

  /// Morphs an existing open Thought Cloud in-place with new text/mood (no blink or re-bloom).
  /// Falls back to a fresh bloom if no thought cloud is currently visible.
  public func morphThoughtInPlace(
    text: String,
    mood: PetThoughtMood,
    theme: UIThemeManifest,
    extendDuration: TimeInterval,
    petScreenFrame: NSRect,
    crownLocalY: CGFloat,
    preferredTailOnLeft: Bool? = nil
  ) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    guard isShowingBubble, case .thought = bubbleView.style else {
      show(
        text: trimmed,
        style: .thought(mood: mood),
        theme: theme,
        duration: extendDuration,
        petScreenFrame: petScreenFrame,
        crownLocalY: crownLocalY,
        preferredTailOnLeft: preferredTailOnLeft
      )
      return
    }
    lastAnchorFrame = petScreenFrame
    lastCrownLocalY = crownLocalY
    let tailOnLeft = chooseTailSide(for: petScreenFrame, preferredTailOnLeft: preferredTailOnLeft)
    bubbleView.tailOnLeft = tailOnLeft
    bubbleView.morphInPlace(
      text: trimmed,
      style: .thought(mood: mood),
      theme: theme,
      extendDuration: extendDuration
    )
    let sz = bubbleView.preferredCanvasSize
    bubbleView.frame = NSRect(origin: .zero, size: sz)
    reposition(for: petScreenFrame, crownLocalY: crownLocalY, size: sz)
    orderFrontRegardless()
    startAnimationTimerIfNeeded()
  }

  public func applyTheme(_ theme: UIThemeManifest) {
    bubbleView.theme = theme
  }

  public func updateAnchor(
    petScreenFrame: NSRect,
    crownLocalY: CGFloat,
    preferredTailOnLeft: Bool? = nil
  ) {
    lastAnchorFrame = petScreenFrame
    lastCrownLocalY = crownLocalY
    guard isShowingBubble else { return }
    let tailOnLeft = chooseTailSide(for: petScreenFrame, preferredTailOnLeft: preferredTailOnLeft)
    if bubbleView.tailOnLeft != tailOnLeft {
      bubbleView.tailOnLeft = tailOnLeft
    }
    reposition(for: petScreenFrame, crownLocalY: crownLocalY, size: bubbleView.preferredCanvasSize)
  }

  public func dismiss() {
    animTimer?.invalidate()
    animTimer = nil
    isShowingBubble = false
    orderOut(nil)
  }

  @objc private func invalidateScreen(_ notification: Notification) { cachedScreen = nil }

  private func visibleFrame(for pet: NSRect) -> NSRect {
    let center = NSPoint(x: pet.midX, y: pet.midY)
    if let cachedScreen, cachedScreen.frame.contains(center) { return cachedScreen.visible }
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main else {
      return BufferWindowController.fallbackVisibleFrame
    }
    cachedScreen = (screen.frame, screen.visibleFrame)
    return screen.visibleFrame
  }

  private func chooseTailSide(for petFrame: NSRect, preferredTailOnLeft: Bool?) -> Bool {
    let vf = visibleFrame(for: petFrame)
    let spaceRight = vf.maxX - petFrame.midX
    let spaceLeft = petFrame.midX - vf.minX
    if let preferred = preferredTailOnLeft {
      // Trail gently behind walking Naiwa when room allows; auto-flip near screen borders so never clipped!
      if preferred {
        return spaceRight >= 210 ? true : (spaceLeft < 210)
      } else {
        return spaceLeft >= 210 ? false : true
      }
    }
    return spaceRight >= 210
  }

  private func reposition(for petFrame: NSRect, crownLocalY: CGFloat, size: NSSize) {
    let vf = visibleFrame(for: petFrame)

    // Anchor cloud right beside & just above Naiwa's temple so it NEVER covers Naiwa's face!
    let crownY = petFrame.minY + crownLocalY
    let rawX: CGFloat = bubbleView.tailOnLeft
      ? (petFrame.midX - 10.0)
      : (petFrame.midX + 10.0 - size.width)
    let rawY: CGFloat = crownY - 12.0

    let clampedX = round(min(max(vf.minX + 8.0, rawX), vf.maxX - size.width - 8.0))
    let clampedY = round(min(max(vf.minY + 12.0, rawY), vf.maxY - size.height - 6.0))
    setFrame(NSRect(x: clampedX, y: clampedY, width: size.width, height: size.height), display: false)
  }

  private func startAnimationTimerIfNeeded() {
    animTimer?.invalidate()
    lastTickTime = CACurrentMediaTime()
    // 24Hz with 8ms coalescing tolerance (down from 60Hz CPU raster loop — >80% lower peak CPU during bubbles!)
    let t = Timer(timeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let now = CACurrentMediaTime()
        let dt = min(0.08, max(1.0 / 60.0, now - self.lastTickTime))
        self.lastTickTime = now
        if !self.bubbleView.advanceAnimation(dt: dt) {
          self.dismiss()
        }
      }
    }
    t.tolerance = 0.008
    RunLoop.main.add(t, forMode: .common)
    animTimer = t
  }
}
