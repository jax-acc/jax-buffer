import AppKit

/// Anatomical touch zones on Adult Naiwa's silhouette, each paired with an unmistakable
/// Retina vector cursor so users read every interaction directly from the pointer itself.
public enum PetBodyZone: String, Sendable, Equatable, CaseIterable {
  case head
  case belly
  case feet

  public var displayName: String {
    switch self {
    case .head: return "小脑袋"
    case .belly: return "圆肚皮"
    case .feet: return "小脚丫"
    }
  }
}

/// Cohesive macOS-native Retina vector cursors crafted specifically for Adult Naiwa:
/// - `.head`: Gentle petting palm + tiny warm heart -> Click for happy smile (or in-place cozy pat when seated)
/// - `.belly`: Playful tickle finger + amber bounce arcs -> Click to burst into belly-laugh
/// - `.feet`: Cute frog webbed footprint + hop trail -> Click to skip out for a rain walk
/// - `grabHold`: Matching closed plush-grip hand -> Drag anywhere to lift & place on window edges
@MainActor
public enum PetCursorKit {
  private static let canvasSize = NSSize(width: 28, height: 28)

  public static let petHeadCursor: NSCursor = {
    NSCursor(image: makePetHeadImage(), hotSpot: NSPoint(x: 13, y: 15))
  }()

  public static let tickleBellyCursor: NSCursor = {
    NSCursor(image: makeTickleBellyImage(), hotSpot: NSPoint(x: 8.5, y: 6.5))
  }()

  public static let stepFeetCursor: NSCursor = {
    NSCursor(image: makeStepFeetImage(), hotSpot: NSPoint(x: 13, y: 13.5))
  }()

  public static let grabHoldCursor: NSCursor = {
    NSCursor(image: makeGrabHoldImage(), hotSpot: NSPoint(x: 14, y: 14))
  }()

  /// Unified warm gentle touch palm cursor used consistently across Naiwa's entire body silhouette
  /// (Axiom 1: zero hidden head/belly/feet rule splits; hover shows one honest touch affordance,
  /// while pressing & dragging switches to `grabHoldCursor`).
  public static var unifiedTouchCursor: NSCursor { petHeadCursor }

  public static func cursor(for zone: PetBodyZone, isSeated: Bool) -> NSCursor {
    _ = zone
    _ = isSeated
    return unifiedTouchCursor
  }

  // MARK: - Shared macOS High-Contrast Vector Rendering Helpers

  private static let inkColor = NSColor(calibratedRed: 0.12, green: 0.11, blue: 0.09, alpha: 1.0)
  private static let ivoryFill = NSColor(calibratedRed: 1.0, green: 0.99, blue: 0.97, alpha: 1.0)
  private static let heartCoral = NSColor(calibratedRed: 0.94, green: 0.40, blue: 0.36, alpha: 1.0)
  private static let tickleAmber = NSColor(calibratedRed: 0.94, green: 0.50, blue: 0.14, alpha: 1.0)
  private static let rainHopBlue = NSColor(calibratedRed: 0.22, green: 0.58, blue: 0.92, alpha: 1.0)
  private static let frogLeafGreen = NSColor(calibratedRed: 0.48, green: 0.68, blue: 0.32, alpha: 1.0)
  private static let frogDarkInk = NSColor(calibratedRed: 0.12, green: 0.16, blue: 0.09, alpha: 1.0)

  private static func renderVectorCursor(_ draw: @escaping (CGContext) -> Void) -> NSImage {
    let vectorImage = NSImage(size: canvasSize, flipped: true) { _ in
      guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
      ctx.setAllowsAntialiasing(true)
      ctx.setShouldAntialias(true)
      ctx.setLineCap(.round)
      ctx.setLineJoin(.round)
      draw(ctx)
      return true
    }
    // Bake concrete @2x & @1x bitmap representations so macOS WindowServer cursor IPC
    // renders crisp Retina hand cursors reliably without lazy NSCustomImageRep deferral.
    let baked = NSImage(size: canvasSize)
    for scale in [2, 1] {
      let pxW = Int(canvasSize.width) * scale
      let pxH = Int(canvasSize.height) * scale
      guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pxW,
        pixelsHigh: pxH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
      ) else { continue }
      rep.size = canvasSize
      if let nsCtx = NSGraphicsContext(bitmapImageRep: rep) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        nsCtx.imageInterpolation = .high
        vectorImage.draw(in: NSRect(origin: .zero, size: canvasSize))
        NSGraphicsContext.restoreGraphicsState()
        baked.addRepresentation(rep)
      }
    }
    baked.isTemplate = false
    return baked.representations.isEmpty ? vectorImage : baked
  }

  private static func drawShadowedHalo(
    in ctx: CGContext,
    path: CGPath,
    haloWidth: CGFloat = 3.2
  ) {
    ctx.saveGState()
    ctx.setShadow(
      offset: CGSize(width: 0.0, height: 1.2),
      blur: 1.8,
      color: NSColor.black.withAlphaComponent(0.30).cgColor
    )
    ctx.addPath(path)
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(haloWidth)
    ctx.strokePath()
    ctx.restoreGState()
  }

  private static func strokeAndFill(
    in ctx: CGContext,
    path: CGPath,
    fill: NSColor,
    stroke: NSColor,
    lineWidth: CGFloat = 1.35,
    haloWidth: CGFloat = 3.3
  ) {
    drawShadowedHalo(in: ctx, path: path, haloWidth: haloWidth)
    ctx.saveGState()
    ctx.addPath(path)
    ctx.setFillColor(fill.cgColor)
    ctx.fillPath()
    ctx.addPath(path)
    ctx.setStrokeColor(stroke.cgColor)
    ctx.setLineWidth(lineWidth)
    ctx.strokePath()
    ctx.restoreGState()
  }

  // MARK: - 1. Pet Head: Gentle Open Petting Palm + Mini Warm Heart

  public static func makePetHeadImage() -> NSImage {
    renderVectorCursor { ctx in
      let hand = CGMutablePath()
      // Wrist base bottom-center -> thumb on left -> 4 soft rounded fingers -> palm right -> wrist
      hand.move(to: CGPoint(x: 9.2, y: 24.5))
      hand.addCurve(to: CGPoint(x: 6.2, y: 19.6), control1: CGPoint(x: 7.4, y: 23.8), control2: CGPoint(x: 6.5, y: 21.8))
      // Thumb
      hand.addCurve(to: CGPoint(x: 4.1, y: 15.6), control1: CGPoint(x: 4.5, y: 18.4), control2: CGPoint(x: 3.4, y: 16.9))
      hand.addCurve(to: CGPoint(x: 6.8, y: 15.2), control1: CGPoint(x: 4.8, y: 14.3), control2: CGPoint(x: 6.1, y: 14.4))
      hand.addLine(to: CGPoint(x: 8.2, y: 16.6))
      // Index finger
      hand.addLine(to: CGPoint(x: 7.4, y: 10.6))
      hand.addCurve(to: CGPoint(x: 10.3, y: 10.3), control1: CGPoint(x: 7.2, y: 8.6), control2: CGPoint(x: 10.1, y: 8.4))
      hand.addLine(to: CGPoint(x: 11.0, y: 14.4))
      // Middle finger (tallest)
      hand.addLine(to: CGPoint(x: 11.1, y: 8.6))
      hand.addCurve(to: CGPoint(x: 14.1, y: 8.6), control1: CGPoint(x: 11.1, y: 6.6), control2: CGPoint(x: 14.1, y: 6.6))
      hand.addLine(to: CGPoint(x: 14.1, y: 14.2))
      // Ring finger
      hand.addLine(to: CGPoint(x: 14.7, y: 9.6))
      hand.addCurve(to: CGPoint(x: 17.5, y: 10.1), control1: CGPoint(x: 14.9, y: 7.7), control2: CGPoint(x: 17.8, y: 8.1))
      hand.addLine(to: CGPoint(x: 16.9, y: 15.0))
      // Pinky finger
      hand.addLine(to: CGPoint(x: 17.9, y: 12.1))
      hand.addCurve(to: CGPoint(x: 20.4, y: 13.0), control1: CGPoint(x: 18.4, y: 10.5), control2: CGPoint(x: 20.9, y: 11.3))
      // Right edge of palm down to wrist
      hand.addCurve(to: CGPoint(x: 18.8, y: 21.8), control1: CGPoint(x: 20.1, y: 16.8), control2: CGPoint(x: 19.7, y: 19.6))
      hand.addCurve(to: CGPoint(x: 16.5, y: 24.5), control1: CGPoint(x: 18.3, y: 23.3), control2: CGPoint(x: 17.6, y: 24.3))
      hand.closeSubpath()

      strokeAndFill(in: ctx, path: hand, fill: ivoryFill, stroke: inkColor, lineWidth: 1.35, haloWidth: 3.3)

      // Subtle warm heart floating right above the petting fingertips
      let heart = CGMutablePath()
      let hx: CGFloat = 21.6
      let hy: CGFloat = 6.2
      heart.move(to: CGPoint(x: hx, y: hy + 2.8))
      heart.addCurve(
        to: CGPoint(x: hx - 3.6, y: hy - 0.8),
        control1: CGPoint(x: hx - 2.3, y: hy + 1.5),
        control2: CGPoint(x: hx - 3.6, y: hy + 0.4)
      )
      heart.addCurve(
        to: CGPoint(x: hx, y: hy - 1.3),
        control1: CGPoint(x: hx - 3.6, y: hy - 2.8),
        control2: CGPoint(x: hx - 0.8, y: hy - 3.0)
      )
      heart.addCurve(
        to: CGPoint(x: hx + 3.6, y: hy - 0.8),
        control1: CGPoint(x: hx + 0.8, y: hy - 3.0),
        control2: CGPoint(x: hx + 3.6, y: hy - 2.8)
      )
      heart.addCurve(
        to: CGPoint(x: hx, y: hy + 2.8),
        control1: CGPoint(x: hx + 3.6, y: hy + 0.4),
        control2: CGPoint(x: hx + 2.3, y: hy + 1.5)
      )
      heart.closeSubpath()

      strokeAndFill(in: ctx, path: heart, fill: heartCoral, stroke: inkColor, lineWidth: 1.0, haloWidth: 2.6)
    }
  }

  // MARK: - 2. Tickle Belly: Playful Pointing Finger + Twin Golden Tickle Ripples

  public static func makeTickleBellyImage() -> NSImage {
    renderVectorCursor { ctx in
      ctx.saveGState()
      ctx.translateBy(x: 0, y: 1.0)
      // Crisp pointing finger aimed cleanly at (8.5, 6.5) with tucked fingers
      let hand = CGMutablePath()
      hand.move(to: CGPoint(x: 11.4, y: 24.4))
      hand.addCurve(to: CGPoint(x: 7.4, y: 19.2), control1: CGPoint(x: 9.2, y: 23.6), control2: CGPoint(x: 8.1, y: 21.4))
      // Thumb on left
      hand.addCurve(to: CGPoint(x: 5.2, y: 15.6), control1: CGPoint(x: 5.6, y: 18.2), control2: CGPoint(x: 4.5, y: 16.9))
      hand.addCurve(to: CGPoint(x: 7.9, y: 15.1), control1: CGPoint(x: 5.9, y: 14.3), control2: CGPoint(x: 7.2, y: 14.4))
      hand.addLine(to: CGPoint(x: 9.0, y: 16.2))
      // Extended playful index finger pointing slightly up-left
      hand.addLine(to: CGPoint(x: 7.2, y: 6.8))
      hand.addCurve(to: CGPoint(x: 10.6, y: 6.2), control1: CGPoint(x: 6.8, y: 4.6), control2: CGPoint(x: 10.2, y: 4.0))
      hand.addLine(to: CGPoint(x: 12.2, y: 13.0))
      // Three curled playful knuckles (middle, ring, pinky)
      hand.addCurve(to: CGPoint(x: 15.4, y: 12.6), control1: CGPoint(x: 12.7, y: 11.4), control2: CGPoint(x: 15.0, y: 11.2))
      hand.addCurve(to: CGPoint(x: 18.4, y: 13.3), control1: CGPoint(x: 16.0, y: 11.8), control2: CGPoint(x: 18.2, y: 11.9))
      hand.addCurve(to: CGPoint(x: 21.1, y: 14.8), control1: CGPoint(x: 19.2, y: 12.7), control2: CGPoint(x: 21.2, y: 13.2))
      // Outer palm down to wrist
      hand.addCurve(to: CGPoint(x: 19.4, y: 22.0), control1: CGPoint(x: 21.2, y: 18.0), control2: CGPoint(x: 20.5, y: 20.3))
      hand.addCurve(to: CGPoint(x: 17.4, y: 24.4), control1: CGPoint(x: 18.8, y: 23.3), control2: CGPoint(x: 18.2, y: 24.2))
      hand.closeSubpath()

      strokeAndFill(in: ctx, path: hand, fill: ivoryFill, stroke: inkColor, lineWidth: 1.35, haloWidth: 3.3)

      // Subtle knuckle tuck lines for crisp macOS hand polish
      ctx.saveGState()
      ctx.setStrokeColor(inkColor.withAlphaComponent(0.65).cgColor)
      ctx.setLineWidth(1.05)
      ctx.move(to: CGPoint(x: 14.8, y: 13.5))
      ctx.addLine(to: CGPoint(x: 15.2, y: 16.2))
      ctx.move(to: CGPoint(x: 17.8, y: 14.1))
      ctx.addLine(to: CGPoint(x: 18.0, y: 16.5))
      ctx.strokePath()
      ctx.restoreGState()

      // Twin joyful tickle / giggle wiggle arcs right around the fingertip!
      let arcs = CGMutablePath()
      // Left wiggle arc
      arcs.move(to: CGPoint(x: 3.9, y: 4.5))
      arcs.addQuadCurve(to: CGPoint(x: 3.9, y: 10.0), control: CGPoint(x: 1.7, y: 7.2))
      // Right wiggle arc
      arcs.move(to: CGPoint(x: 13.8, y: 3.5))
      arcs.addQuadCurve(to: CGPoint(x: 16.2, y: 8.2), control: CGPoint(x: 16.5, y: 5.2))
      // Tiny giggle spark ray above fingertip
      arcs.move(to: CGPoint(x: 8.6, y: 1.8))
      arcs.addLine(to: CGPoint(x: 8.9, y: 3.2))

      drawShadowedHalo(in: ctx, path: arcs, haloWidth: 3.4)
      ctx.saveGState()
      ctx.addPath(arcs)
      ctx.setStrokeColor(tickleAmber.cgColor)
      ctx.setLineWidth(1.65)
      ctx.strokePath()
      ctx.restoreGState()
      ctx.restoreGState()
    }
  }

  // MARK: - 3. Tap Feet: Cute Frog Webbed Footprint + Playful Hop Arcs

  public static func makeStepFeetImage() -> NSImage {
    renderVectorCursor { ctx in
      // Adorable 3-toed webbed frog foot echoing Adult Naiwa's own feet!
      let foot = CGMutablePath()
      // Heel bottom
      foot.move(to: CGPoint(x: 12.2, y: 23.6))
      // Left outer edge up to left toe tip
      foot.addCurve(to: CGPoint(x: 5.4, y: 12.6), control1: CGPoint(x: 8.6, y: 23.0), control2: CGPoint(x: 6.4, y: 17.6))
      // Left toe rounded pad
      foot.addCurve(to: CGPoint(x: 8.6, y: 10.6), control1: CGPoint(x: 4.4, y: 10.4), control2: CGPoint(x: 7.4, y: 8.8))
      // Webbing dip between left & center toe
      foot.addQuadCurve(to: CGPoint(x: 10.8, y: 11.4), control: CGPoint(x: 9.6, y: 13.4))
      // Center toe (tallest)
      foot.addLine(to: CGPoint(x: 10.9, y: 7.8))
      foot.addCurve(to: CGPoint(x: 14.3, y: 7.8), control1: CGPoint(x: 11.0, y: 5.4), control2: CGPoint(x: 14.2, y: 5.4))
      foot.addLine(to: CGPoint(x: 14.4, y: 11.5))
      // Webbing dip between center & right toe
      foot.addQuadCurve(to: CGPoint(x: 16.8, y: 10.9), control: CGPoint(x: 15.6, y: 13.6))
      // Right toe rounded pad
      foot.addCurve(to: CGPoint(x: 19.8, y: 13.1), control1: CGPoint(x: 18.2, y: 9.1), control2: CGPoint(x: 20.9, y: 11.0))
      // Right outer edge back to heel
      foot.addCurve(to: CGPoint(x: 12.2, y: 23.6), control1: CGPoint(x: 18.4, y: 18.0), control2: CGPoint(x: 15.9, y: 23.6))
      foot.closeSubpath()

      strokeAndFill(in: ctx, path: foot, fill: frogLeafGreen, stroke: frogDarkInk, lineWidth: 1.35, haloWidth: 3.4)

      // Soft warm cream sole highlight inside the webbed foot
      ctx.saveGState()
      ctx.setFillColor(ivoryFill.withAlphaComponent(0.55).cgColor)
      ctx.fillEllipse(in: CGRect(x: 10.1, y: 15.4, width: 4.8, height: 5.2))
      ctx.restoreGState()

      // Playful rain-blue hop-arc to the top-right (instantly hints rain-walk stride!)
      let hop = CGMutablePath()
      hop.move(to: CGPoint(x: 18.8, y: 5.4))
      hop.addQuadCurve(to: CGPoint(x: 24.4, y: 9.2), control: CGPoint(x: 22.8, y: 4.8))
      // Little chevron arrow head at end of hop arc
      hop.move(to: CGPoint(x: 22.1, y: 8.8))
      hop.addLine(to: CGPoint(x: 24.6, y: 9.4))
      hop.addLine(to: CGPoint(x: 24.3, y: 6.8))

      drawShadowedHalo(in: ctx, path: hop, haloWidth: 3.2)
      ctx.saveGState()
      ctx.addPath(hop)
      ctx.setStrokeColor(rainHopBlue.cgColor)
      ctx.setLineWidth(1.65)
      ctx.strokePath()
      ctx.restoreGState()
    }
  }

  // MARK: - 4. Drag / Lift Anywhere: Matching Closed Plush-Grip Hand

  public static func makeGrabHoldImage() -> NSImage {
    renderVectorCursor { ctx in
      let fist = CGMutablePath()
      fist.move(to: CGPoint(x: 10.2, y: 23.8))
      fist.addCurve(to: CGPoint(x: 6.4, y: 18.4), control1: CGPoint(x: 7.8, y: 22.9), control2: CGPoint(x: 6.6, y: 20.8))
      // Tucked thumb on left
      fist.addCurve(to: CGPoint(x: 5.8, y: 14.0), control1: CGPoint(x: 5.1, y: 17.0), control2: CGPoint(x: 4.8, y: 15.2))
      fist.addCurve(to: CGPoint(x: 8.4, y: 12.8), control1: CGPoint(x: 6.4, y: 12.9), control2: CGPoint(x: 7.5, y: 12.5))
      // 4 curled fingers across top
      fist.addCurve(to: CGPoint(x: 11.4, y: 10.8), control1: CGPoint(x: 8.2, y: 10.5), control2: CGPoint(x: 11.0, y: 9.8))
      fist.addCurve(to: CGPoint(x: 14.6, y: 10.5), control1: CGPoint(x: 11.8, y: 9.4), control2: CGPoint(x: 14.4, y: 9.3))
      fist.addCurve(to: CGPoint(x: 17.8, y: 11.1), control1: CGPoint(x: 15.0, y: 9.7), control2: CGPoint(x: 17.6, y: 9.8))
      fist.addCurve(to: CGPoint(x: 20.6, y: 12.8), control1: CGPoint(x: 18.6, y: 10.4), control2: CGPoint(x: 20.7, y: 11.1))
      // Outer right palm to wrist
      fist.addCurve(to: CGPoint(x: 19.2, y: 21.4), control1: CGPoint(x: 20.9, y: 16.5), control2: CGPoint(x: 20.4, y: 19.6))
      fist.addCurve(to: CGPoint(x: 17.2, y: 23.8), control1: CGPoint(x: 18.6, y: 22.8), control2: CGPoint(x: 18.0, y: 23.6))
      fist.closeSubpath()

      strokeAndFill(in: ctx, path: fist, fill: ivoryFill, stroke: inkColor, lineWidth: 1.35, haloWidth: 3.3)

      // Clean finger-curl creases
      ctx.saveGState()
      ctx.setStrokeColor(inkColor.withAlphaComponent(0.75).cgColor)
      ctx.setLineWidth(1.15)
      for (x, y1, y2) in [(11.3, 11.0, 15.6), (14.5, 10.8, 15.8), (17.6, 11.4, 15.8)] as [(CGFloat, CGFloat, CGFloat)] {
        ctx.move(to: CGPoint(x: x, y: y1))
        ctx.addLine(to: CGPoint(x: x, y: y2))
      }
      ctx.strokePath()
      ctx.restoreGState()
    }
  }
}
