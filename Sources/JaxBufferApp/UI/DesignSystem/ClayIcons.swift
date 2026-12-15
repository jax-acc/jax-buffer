import PetCore
import SwiftUI

/// Bespoke warm-clay dual-tone illustrated vector icons strictly conforming to
/// `docs/design/ui-kit-standard.md` Section 5 (round 1.5-1.7pt strokes + warm clay washes).
public enum ClayIcons {}

/// Iconic Naiwa square rounded eye mark (`radius = 28%`).
public struct ClayBrandEyeMark: View {
  let theme: ThemeController
  var size: CGFloat = 18

  public init(theme: ThemeController, size: CGFloat = 18) {
    self.theme = theme
    self.size = size
  }

  public var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        .fill(theme.brandEyeBg)
        .frame(width: size, height: size)
      Circle()
        .fill(theme.brandEyeIris)
        .frame(width: size * 0.58, height: size * 0.58)
      Circle()
        .fill(theme.brandEyePupil)
        .frame(width: size * 0.29, height: size * 0.29)
    }
  }
}

/// ⚡ Warm clay energy spark icon (Charge main page).
public struct ClayChargeSparkIcon: View {
  let theme: ThemeController
  let active: Bool
  var size: CGFloat = 16

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 20.0
      var p = Path()
      p.move(to: CGPoint(x: 11.2 * s, y: 2.5 * s))
      p.addLine(to: CGPoint(x: 4.8 * s, y: 11.0 * s))
      p.addLine(to: CGPoint(x: 10.0 * s, y: 11.0 * s))
      p.addLine(to: CGPoint(x: 8.8 * s, y: 17.5 * s))
      p.addLine(to: CGPoint(x: 15.2 * s, y: 9.0 * s))
      p.addLine(to: CGPoint(x: 10.0 * s, y: 9.0 * s))
      p.closeSubpath()

      if active {
        ctx.fill(p, with: .color(theme.clayBody.opacity(theme.isDark ? 0.35 : 0.55)))
      }
      let stroke = active ? theme.clayIllustrationStroke : theme.inkMuted
      ctx.stroke(
        p,
        with: .color(stroke),
        style: StrokeStyle(lineWidth: 1.55 * s, lineCap: .round, lineJoin: .round)
      )
    }
    .frame(width: size, height: size)
  }
}

/// 🐸 Plump clay frog tummy icon hugging its belly (Vault / Consumed Energy page).
public struct ClayFrogTummyIcon: View {
  let theme: ThemeController
  let active: Bool
  let hasItems: Bool
  var size: CGFloat = 17

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 24.0
      let stroke = active ? theme.clayIllustrationStroke : theme.inkMuted

      var bodyPath = Path()
      bodyPath.move(to: CGPoint(x: 5.5 * s, y: 13.8 * s))
      bodyPath.addCurve(
        to: CGPoint(x: 12.0 * s, y: 5.8 * s),
        control1: CGPoint(x: 5.5 * s, y: 9.2 * s),
        control2: CGPoint(x: 8.2 * s, y: 5.8 * s)
      )
      bodyPath.addCurve(
        to: CGPoint(x: 18.5 * s, y: 13.8 * s),
        control1: CGPoint(x: 15.8 * s, y: 5.8 * s),
        control2: CGPoint(x: 18.5 * s, y: 9.2 * s)
      )
      bodyPath.addCurve(
        to: CGPoint(x: 12.0 * s, y: 19.8 * s),
        control1: CGPoint(x: 18.5 * s, y: 17.6 * s),
        control2: CGPoint(x: 15.8 * s, y: 19.8 * s)
      )
      bodyPath.addCurve(
        to: CGPoint(x: 5.5 * s, y: 13.8 * s),
        control1: CGPoint(x: 8.2 * s, y: 19.8 * s),
        control2: CGPoint(x: 5.5 * s, y: 17.6 * s)
      )

      if active {
        ctx.fill(bodyPath, with: .color(theme.clayBody.opacity(theme.isDark ? 0.26 : 0.45)))
      } else if hasItems {
        ctx.fill(bodyPath, with: .color(theme.isDark ? theme.clayBelly.opacity(0.10) : theme.clayPaw.opacity(0.12)))
      }
      ctx.stroke(bodyPath, with: .color(stroke), style: StrokeStyle(lineWidth: 1.7 * s, lineCap: .round, lineJoin: .round))

      // Inner oat belly patch (plumps when carrying energy!)
      let rx: CGFloat = (hasItems ? 4.1 : 3.0) * s
      let ry: CGFloat = (hasItems ? 3.3 : 2.4) * s
      let bellyRect = CGRect(x: 12.0 * s - rx, y: 14.2 * s - ry, width: rx * 2, height: ry * 2)
      let bellyPath = Path(ellipseIn: bellyRect)
      if hasItems {
        ctx.fill(bellyPath, with: .color(theme.clayBelly.opacity(theme.isDark ? 0.25 : 0.80)))
      }
      ctx.stroke(bellyPath, with: .color(stroke.opacity(0.85)), style: StrokeStyle(lineWidth: 1.2 * s))

      // Two hugging olive paws
      var leftPaw = Path()
      leftPaw.move(to: CGPoint(x: 5.2 * s, y: 12.8 * s))
      leftPaw.addCurve(
        to: CGPoint(x: 8.1 * s, y: 14.1 * s),
        control1: CGPoint(x: 6.6 * s, y: 12.8 * s),
        control2: CGPoint(x: 7.5 * s, y: 13.4 * s)
      )
      var rightPaw = Path()
      rightPaw.move(to: CGPoint(x: 18.8 * s, y: 12.8 * s))
      rightPaw.addCurve(
        to: CGPoint(x: 15.9 * s, y: 14.1 * s),
        control1: CGPoint(x: 17.4 * s, y: 12.8 * s),
        control2: CGPoint(x: 16.5 * s, y: 13.4 * s)
      )
      let pawColor = active ? theme.clayPaw : stroke
      ctx.stroke(leftPaw, with: .color(pawColor), style: StrokeStyle(lineWidth: 2.0 * s, lineCap: .round))
      ctx.stroke(rightPaw, with: .color(pawColor), style: StrokeStyle(lineWidth: 2.0 * s, lineCap: .round))
    }
    .frame(width: size, height: size)
  }
}

/// ⚙ Tactile warm clay dial sliders (Settings entry).
public struct ClaySettingsSlidersIcon: View {
  let theme: ThemeController
  let active: Bool
  var size: CGFloat = 16

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 20.0
      let stroke = active ? theme.clayIllustrationStroke : theme.inkMuted
      let knobFill = active ? theme.clayBody : theme.clayKnobFill

      var line1 = Path()
      line1.move(to: CGPoint(x: 3.5 * s, y: 6.5 * s))
      line1.addLine(to: CGPoint(x: 16.5 * s, y: 6.5 * s))
      ctx.stroke(line1, with: .color(stroke.opacity(0.6)), style: StrokeStyle(lineWidth: 1.65 * s, lineCap: .round))

      var line2 = Path()
      line2.move(to: CGPoint(x: 3.5 * s, y: 13.5 * s))
      line2.addLine(to: CGPoint(x: 16.5 * s, y: 13.5 * s))
      ctx.stroke(line2, with: .color(stroke.opacity(0.6)), style: StrokeStyle(lineWidth: 1.65 * s, lineCap: .round))

      let k1 = Path(ellipseIn: CGRect(x: 5.5 * s, y: 4.0 * s, width: 5.0 * s, height: 5.0 * s))
      let k2 = Path(ellipseIn: CGRect(x: 10.5 * s, y: 11.0 * s, width: 5.0 * s, height: 5.0 * s))
      ctx.fill(k1, with: .color(knobFill))
      ctx.stroke(k1, with: .color(stroke), style: StrokeStyle(lineWidth: 1.5 * s))
      ctx.fill(k2, with: .color(knobFill))
      ctx.stroke(k2, with: .color(stroke), style: StrokeStyle(lineWidth: 1.5 * s))
    }
    .frame(width: size, height: size)
  }
}

/// 3-state expressive Naiwa companion mode face illustrations (`silent` / `low` / `balanced`).
public struct ClayVibeFaceIcon: View {
  let level: InitiativeLevel
  let theme: ThemeController
  let active: Bool
  var size: CGFloat = 19

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 24.0
      let stroke = active ? theme.clayFaceStroke : theme.inkMuted

      var head = Path()
      head.move(to: CGPoint(x: 5.0 * s, y: 14.6 * s))
      head.addCurve(
        to: CGPoint(x: 12.0 * s, y: 5.6 * s),
        control1: CGPoint(x: 5.0 * s, y: 9.3 * s),
        control2: CGPoint(x: 8.1 * s, y: 5.6 * s)
      )
      head.addCurve(
        to: CGPoint(x: 19.0 * s, y: 14.6 * s),
        control1: CGPoint(x: 15.9 * s, y: 5.6 * s),
        control2: CGPoint(x: 19.0 * s, y: 9.3 * s)
      )
      head.addCurve(
        to: CGPoint(x: 12.0 * s, y: 19.6 * s),
        control1: CGPoint(x: 19.0 * s, y: 17.7 * s),
        control2: CGPoint(x: 16.2 * s, y: 19.6 * s)
      )
      head.addCurve(
        to: CGPoint(x: 5.0 * s, y: 14.6 * s),
        control1: CGPoint(x: 7.8 * s, y: 19.6 * s),
        control2: CGPoint(x: 5.0 * s, y: 17.7 * s)
      )

      if active {
        ctx.fill(head, with: .color(level == .silent ? theme.clayBelly : theme.clayBody))
      }
      ctx.stroke(head, with: .color(stroke), style: StrokeStyle(lineWidth: 1.5 * s, lineCap: .round, lineJoin: .round))

      switch level {
      case .silent:
        // Sleeping closed eyes + tiny z
        var leftEye = Path()
        leftEye.move(to: CGPoint(x: 8.3 * s, y: 12.2 * s))
        leftEye.addQuadCurve(to: CGPoint(x: 10.7 * s, y: 12.2 * s), control: CGPoint(x: 9.5 * s, y: 13.4 * s))
        var rightEye = Path()
        rightEye.move(to: CGPoint(x: 13.3 * s, y: 12.2 * s))
        rightEye.addQuadCurve(to: CGPoint(x: 15.7 * s, y: 12.2 * s), control: CGPoint(x: 14.5 * s, y: 13.4 * s))
        var mouth = Path()
        mouth.move(to: CGPoint(x: 10.8 * s, y: 15.4 * s))
        mouth.addLine(to: CGPoint(x: 13.2 * s, y: 15.4 * s))
        ctx.stroke(leftEye, with: .color(stroke), style: StrokeStyle(lineWidth: 1.5 * s, lineCap: .round))
        ctx.stroke(rightEye, with: .color(stroke), style: StrokeStyle(lineWidth: 1.5 * s, lineCap: .round))
        ctx.stroke(mouth, with: .color(stroke), style: StrokeStyle(lineWidth: 1.4 * s, lineCap: .round))

        var zPath = Path()
        zPath.move(to: CGPoint(x: 17.2 * s, y: 4.5 * s))
        zPath.addLine(to: CGPoint(x: 20.0 * s, y: 4.5 * s))
        zPath.addLine(to: CGPoint(x: 17.4 * s, y: 7.3 * s))
        zPath.addLine(to: CGPoint(x: 20.2 * s, y: 7.3 * s))
        ctx.stroke(
          zPath,
          with: .color(active ? theme.accentPrimary : theme.inkMuted),
          style: StrokeStyle(lineWidth: 1.4 * s, lineCap: .round, lineJoin: .round)
        )

      case .low:
        // Deadpan staring Naiwa eyes + flat mouth
        drawEye(ctx: &ctx, cx: 9.2 * s, cy: 11.4 * s, pupilOffsetX: -0.2 * s, s: s, active: active, stroke: stroke)
        drawEye(ctx: &ctx, cx: 14.8 * s, cy: 11.4 * s, pupilOffsetX: -0.2 * s, s: s, active: active, stroke: stroke)
        var mouth = Path()
        mouth.move(to: CGPoint(x: 9.8 * s, y: 15.2 * s))
        mouth.addLine(to: CGPoint(x: 14.2 * s, y: 15.2 * s))
        ctx.stroke(mouth, with: .color(stroke), style: StrokeStyle(lineWidth: 1.5 * s, lineCap: .round))

      case .balanced, .custom:
        // Sparkling lively smile + 4-point star
        drawEye(ctx: &ctx, cx: 9.2 * s, cy: 11.5 * s, pupilOffsetX: 0, s: s, active: active, stroke: stroke)
        drawEye(ctx: &ctx, cx: 14.8 * s, cy: 11.5 * s, pupilOffsetX: 0, s: s, active: active, stroke: stroke)
        var smile = Path()
        smile.move(to: CGPoint(x: 9.8 * s, y: 15.0 * s))
        smile.addQuadCurve(to: CGPoint(x: 14.2 * s, y: 15.0 * s), control: CGPoint(x: 12.0 * s, y: 16.9 * s))
        ctx.stroke(smile, with: .color(stroke), style: StrokeStyle(lineWidth: 1.5 * s, lineCap: .round))

        var star = Path()
        star.move(to: CGPoint(x: 18.6 * s, y: 3.5 * s))
        star.addLine(to: CGPoint(x: 19.1 * s, y: 5.1 * s))
        star.addLine(to: CGPoint(x: 20.7 * s, y: 5.6 * s))
        star.addLine(to: CGPoint(x: 19.1 * s, y: 6.1 * s))
        star.addLine(to: CGPoint(x: 18.6 * s, y: 7.7 * s))
        star.addLine(to: CGPoint(x: 18.1 * s, y: 6.1 * s))
        star.addLine(to: CGPoint(x: 16.5 * s, y: 5.6 * s))
        star.addLine(to: CGPoint(x: 18.1 * s, y: 5.1 * s))
        star.closeSubpath()
        ctx.fill(star, with: .color(active ? theme.accentPrimary : theme.inkMuted))
      }
    }
    .frame(width: size, height: size)
  }

  private func drawEye(
    ctx: inout GraphicsContext,
    cx: CGFloat,
    cy: CGFloat,
    pupilOffsetX: CGFloat,
    s: CGFloat,
    active: Bool,
    stroke: Color
  ) {
    let r = 2.1 * s
    let iris = Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
    if active {
      ctx.fill(iris, with: .color(theme.brandEyeIris))
    }
    ctx.stroke(iris, with: .color(stroke), style: StrokeStyle(lineWidth: 1.1 * s))
    let pr = 1.0 * s
    let pupil = Path(ellipseIn: CGRect(x: cx + pupilOffsetX - pr, y: cy - pr, width: pr * 2, height: pr * 2))
    ctx.fill(pupil, with: .color(stroke))
  }
}

/// ✈ Warm clay folded paper-dart stamp (Delivered status).
public struct ClayDeliveredDartIcon: View {
  let theme: ThemeController
  var size: CGFloat = 15

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 18.0
      var p = Path()
      p.move(to: CGPoint(x: 2.8 * s, y: 8.9 * s))
      p.addLine(to: CGPoint(x: 14.8 * s, y: 3.6 * s))
      p.addLine(to: CGPoint(x: 11.6 * s, y: 14.8 * s))
      p.addLine(to: CGPoint(x: 8.6 * s, y: 10.6 * s))
      p.closeSubpath()
      ctx.fill(p, with: .color(theme.stampMuted.opacity(0.22)))
      ctx.stroke(p, with: .color(theme.stampMuted), style: StrokeStyle(lineWidth: 1.45 * s, lineJoin: .round))

      var fold = Path()
      fold.move(to: CGPoint(x: 8.6 * s, y: 10.6 * s))
      fold.addLine(to: CGPoint(x: 14.5 * s, y: 3.9 * s))
      ctx.stroke(fold, with: .color(theme.stampMuted), style: StrokeStyle(lineWidth: 1.35 * s, lineCap: .round))
    }
    .frame(width: size, height: size)
  }
}

/// Soft clay stacked dual-sheet copy icon.
public struct ClayCopySheetsIcon: View {
  let theme: ThemeController
  var size: CGFloat = 15

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 18.0
      let front = Path(roundedRect: CGRect(x: 6.2 * s, y: 5.8 * s, width: 8.3 * s, height: 9.4 * s), cornerRadius: 2.2 * s)
      ctx.fill(front, with: .color(theme.controlTrackSurface))
      ctx.stroke(front, with: .color(theme.inkSecondary), style: StrokeStyle(lineWidth: 1.45 * s))

      var back = Path()
      back.move(to: CGPoint(x: 11.6 * s, y: 5.6 * s))
      back.addLine(to: CGPoint(x: 11.6 * s, y: 4.5 * s))
      back.addQuadCurve(to: CGPoint(x: 9.8 * s, y: 2.8 * s), control: CGPoint(x: 11.6 * s, y: 2.8 * s))
      back.addLine(to: CGPoint(x: 5.3 * s, y: 2.8 * s))
      back.addQuadCurve(to: CGPoint(x: 3.5 * s, y: 4.5 * s), control: CGPoint(x: 3.5 * s, y: 2.8 * s))
      back.addLine(to: CGPoint(x: 3.5 * s, y: 10.8 * s))
      back.addQuadCurve(to: CGPoint(x: 5.1 * s, y: 12.5 * s), control: CGPoint(x: 3.5 * s, y: 12.4 * s))
      ctx.stroke(back, with: .color(theme.inkMuted), style: StrokeStyle(lineWidth: 1.4 * s, lineCap: .round))
    }
    .frame(width: size, height: size)
  }
}

/// Playful open-mouth mini clay frog icon (Feed to charge Naiwa).
public struct ClayFeedFrogIcon: View {
  let theme: ThemeController
  var size: CGFloat = 16

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 20.0
      let stroke = theme.isDark ? theme.accentPrimary : ThemeColorParser.color(hex: "#9C6D0B")

      var mouth = Path()
      mouth.move(to: CGPoint(x: 4.2 * s, y: 10.5 * s))
      mouth.addCurve(
        to: CGPoint(x: 10.4 * s, y: 4.0 * s),
        control1: CGPoint(x: 4.2 * s, y: 6.6 * s),
        control2: CGPoint(x: 6.8 * s, y: 4.0 * s)
      )
      mouth.addCurve(
        to: CGPoint(x: 16.0 * s, y: 9.8 * s),
        control1: CGPoint(x: 13.6 * s, y: 4.0 * s),
        control2: CGPoint(x: 16.0 * s, y: 6.2 * s)
      )
      mouth.addCurve(
        to: CGPoint(x: 10.2 * s, y: 16.4 * s),
        control1: CGPoint(x: 16.0 * s, y: 13.8 * s),
        control2: CGPoint(x: 13.6 * s, y: 16.4 * s)
      )
      mouth.addCurve(
        to: CGPoint(x: 4.2 * s, y: 11.8 * s),
        control1: CGPoint(x: 7.2 * s, y: 16.4 * s),
        control2: CGPoint(x: 4.8 * s, y: 14.5 * s)
      )
      mouth.addLine(to: CGPoint(x: 8.8 * s, y: 10.5 * s))
      mouth.closeSubpath()

      ctx.fill(mouth, with: .color(theme.clayBody.opacity(theme.isDark ? 0.28 : 0.44)))
      ctx.stroke(mouth, with: .color(stroke), style: StrokeStyle(lineWidth: 1.5 * s, lineCap: .round, lineJoin: .round))

      let eye = Path(ellipseIn: CGRect(x: 10.0 * s, y: 6.2 * s, width: 2.4 * s, height: 2.4 * s))
      ctx.fill(eye, with: .color(stroke))
      let morsel = Path(ellipseIn: CGRect(x: 3.55 * s, y: 9.15 * s, width: 2.5 * s, height: 2.5 * s))
      ctx.fill(morsel, with: .color(theme.accentPrimary))
    }
    .frame(width: size, height: size)
  }
}

/// Spit-back return arrow icon (Vault -> Charge).
public struct ClaySpitBackIcon: View {
  let theme: ThemeController
  var size: CGFloat = 16

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 20.0
      var head = Path()
      head.move(to: CGPoint(x: 8.0 * s, y: 6.5 * s))
      head.addLine(to: CGPoint(x: 4.2 * s, y: 10.0 * s))
      head.addLine(to: CGPoint(x: 8.0 * s, y: 13.5 * s))
      ctx.stroke(head, with: .color(theme.accentPrimary), style: StrokeStyle(lineWidth: 1.8 * s, lineCap: .round, lineJoin: .round))

      var stem = Path()
      stem.move(to: CGPoint(x: 4.8 * s, y: 10.0 * s))
      stem.addLine(to: CGPoint(x: 12.2 * s, y: 10.0 * s))
      stem.addCurve(
        to: CGPoint(x: 15.8 * s, y: 13.5 * s),
        control1: CGPoint(x: 14.4 * s, y: 10.0 * s),
        control2: CGPoint(x: 15.8 * s, y: 11.4 * s)
      )
      stem.addCurve(
        to: CGPoint(x: 13.8 * s, y: 16.2 * s),
        control1: CGPoint(x: 15.8 * s, y: 14.8 * s),
        control2: CGPoint(x: 15.0 * s, y: 15.8 * s)
      )
      ctx.stroke(stem, with: .color(theme.accentPrimary), style: StrokeStyle(lineWidth: 1.7 * s, lineCap: .round))
    }
    .frame(width: size, height: size)
  }
}

/// Warm terracotta sweep broom icon (Clear Vault).
public struct ClaySweepIcon: View {
  let theme: ThemeController
  var size: CGFloat = 15

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 18.0
      var handle = Path()
      handle.move(to: CGPoint(x: 11.5 * s, y: 2.8 * s))
      handle.addLine(to: CGPoint(x: 8.8 * s, y: 7.5 * s))
      ctx.stroke(handle, with: .color(theme.destructiveWarm), style: StrokeStyle(lineWidth: 1.6 * s, lineCap: .round))

      var brush = Path()
      brush.move(to: CGPoint(x: 5.2 * s, y: 7.5 * s))
      brush.addLine(to: CGPoint(x: 12.4 * s, y: 7.5 * s))
      brush.addLine(to: CGPoint(x: 13.8 * s, y: 14.5 * s))
      brush.addQuadCurve(to: CGPoint(x: 12.8 * s, y: 15.2 * s), control: CGPoint(x: 13.9 * s, y: 15.2 * s))
      brush.addLine(to: CGPoint(x: 4.8 * s, y: 15.2 * s))
      brush.addQuadCurve(to: CGPoint(x: 3.8 * s, y: 14.5 * s), control: CGPoint(x: 3.7 * s, y: 15.2 * s))
      brush.closeSubpath()
      ctx.fill(brush, with: .color(theme.destructiveWarm.opacity(0.16)))
      ctx.stroke(brush, with: .color(theme.destructiveWarm), style: StrokeStyle(lineWidth: 1.4 * s, lineJoin: .round))
    }
    .frame(width: size, height: size)
  }
}

/// Soft rounded clay paperclip icon (replaces system emoji 📎).
public struct ClayPaperclipIcon: View {
  let theme: ThemeController
  var size: CGFloat = 11

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 16.0
      var p = Path()
      p.move(to: CGPoint(x: 11.6 * s, y: 5.2 * s))
      p.addLine(to: CGPoint(x: 6.6 * s, y: 10.2 * s))
      p.addCurve(
        to: CGPoint(x: 3.8 * s, y: 10.2 * s),
        control1: CGPoint(x: 5.8 * s, y: 11.0 * s),
        control2: CGPoint(x: 4.6 * s, y: 11.0 * s)
      )
      p.addCurve(
        to: CGPoint(x: 3.8 * s, y: 7.4 * s),
        control1: CGPoint(x: 3.0 * s, y: 9.4 * s),
        control2: CGPoint(x: 3.0 * s, y: 8.2 * s)
      )
      p.addLine(to: CGPoint(x: 9.3 * s, y: 1.9 * s))
      p.addCurve(
        to: CGPoint(x: 13.6 * s, y: 1.9 * s),
        control1: CGPoint(x: 10.5 * s, y: 0.7 * s),
        control2: CGPoint(x: 12.4 * s, y: 0.7 * s)
      )
      p.addCurve(
        to: CGPoint(x: 13.6 * s, y: 6.2 * s),
        control1: CGPoint(x: 14.8 * s, y: 3.1 * s),
        control2: CGPoint(x: 14.8 * s, y: 5.0 * s)
      )
      p.addLine(to: CGPoint(x: 8.1 * s, y: 11.7 * s))
      p.addCurve(
        to: CGPoint(x: 2.0 * s, y: 11.7 * s),
        control1: CGPoint(x: 6.4 * s, y: 13.4 * s),
        control2: CGPoint(x: 3.7 * s, y: 13.4 * s)
      )
      ctx.stroke(p, with: .color(theme.inkMuted), style: StrokeStyle(lineWidth: 1.5 * s, lineCap: .round))
    }
    .frame(width: size, height: size)
  }
}

/// Crisp warm back chevron for subpage return button.
public struct ClayBackChevronIcon: View {
  let color: Color
  var size: CGFloat = 15

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 18.0
      var p = Path()
      p.move(to: CGPoint(x: 11.0 * s, y: 4.2 * s))
      p.addLine(to: CGPoint(x: 6.2 * s, y: 9.0 * s))
      p.addLine(to: CGPoint(x: 11.0 * s, y: 13.8 * s))
      ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.9 * s, lineCap: .round, lineJoin: .round))
    }
    .frame(width: size, height: size)
  }
}

/// Enter return arrow for input submission.
public struct ClayEnterArrowIcon: View {
  let color: Color
  var size: CGFloat = 16

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 20.0
      var stem = Path()
      stem.move(to: CGPoint(x: 15.5 * s, y: 5.5 * s))
      stem.addLine(to: CGPoint(x: 15.5 * s, y: 10.5 * s))
      stem.addQuadCurve(to: CGPoint(x: 13.0 * s, y: 13.0 * s), control: CGPoint(x: 15.5 * s, y: 13.0 * s))
      stem.addLine(to: CGPoint(x: 5.5 * s, y: 13.0 * s))
      ctx.stroke(stem, with: .color(color), style: StrokeStyle(lineWidth: 1.9 * s, lineCap: .round))

      var head = Path()
      head.move(to: CGPoint(x: 8.5 * s, y: 9.8 * s))
      head.addLine(to: CGPoint(x: 5.0 * s, y: 13.0 * s))
      head.addLine(to: CGPoint(x: 8.5 * s, y: 16.2 * s))
      ctx.stroke(head, with: .color(color), style: StrokeStyle(lineWidth: 1.9 * s, lineCap: .round, lineJoin: .round))
    }
    .frame(width: size, height: size)
  }
}

/// Top-center tactile collapse handle morphing smoothly into a warm clay chevron tab on hover.
public struct ClayCollapseFlapHandle: View {
  let theme: ThemeController
  let isHovered: Bool

  public var body: some View {
    ZStack {
      Capsule()
        .fill(theme.tuckHandleBar)
        .frame(width: isHovered ? 12 : 28, height: 3.5)
        .opacity(isHovered ? 0.0 : 1.0)

      ZStack {
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
          .fill(theme.controlTrackSurface)
          .frame(width: 22, height: 14)
        Canvas { ctx, sz in
          var p = Path()
          p.move(to: CGPoint(x: 7.5, y: 5.2))
          p.addLine(to: CGPoint(x: 11.0, y: 8.6))
          p.addLine(to: CGPoint(x: 14.5, y: 5.2))
          ctx.stroke(p, with: .color(theme.inkSecondary), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 22, height: 14)
      }
      .opacity(isHovered ? 1.0 : 0.0)
      .offset(y: isHovered ? 0 : -3)
    }
    .animation(.spring(response: 0.22, dampingFraction: 0.78), value: isHovered)
  }
}

/// Restrained matte-clay inline edit pencil icon.
public struct ClayEditPencilIcon: View {
  let theme: ThemeController
  var size: CGFloat = 15

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 18.0
      var body = Path()
      body.move(to: CGPoint(x: 11.8 * s, y: 3.4 * s))
      body.addLine(to: CGPoint(x: 14.6 * s, y: 6.2 * s))
      body.addLine(to: CGPoint(x: 6.4 * s, y: 14.4 * s))
      body.addLine(to: CGPoint(x: 3.2 * s, y: 14.8 * s))
      body.addLine(to: CGPoint(x: 3.6 * s, y: 11.6 * s))
      body.closeSubpath()
      ctx.fill(body, with: .color(theme.controlTrackSurface))
      ctx.stroke(body, with: .color(theme.inkSecondary), style: StrokeStyle(lineWidth: 1.4 * s, lineCap: .round, lineJoin: .round))

      var nib = Path()
      nib.move(to: CGPoint(x: 9.8 * s, y: 5.4 * s))
      nib.addLine(to: CGPoint(x: 12.6 * s, y: 8.2 * s))
      ctx.stroke(nib, with: .color(theme.inkMuted), style: StrokeStyle(lineWidth: 1.25 * s, lineCap: .round))
    }
    .frame(width: size, height: size)
  }
}

/// Restrained matte-clay delete icon for permanent removal of cards/attachments.
public struct ClayTrashCanIcon: View {
  let theme: ThemeController
  var size: CGFloat = 15

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 18.0
      var lid = Path()
      lid.move(to: CGPoint(x: 3.6 * s, y: 5.2 * s))
      lid.addLine(to: CGPoint(x: 14.4 * s, y: 5.2 * s))
      ctx.stroke(lid, with: .color(theme.inkSecondary), style: StrokeStyle(lineWidth: 1.45 * s, lineCap: .round))

      var handle = Path()
      handle.move(to: CGPoint(x: 7.0 * s, y: 5.2 * s))
      handle.addLine(to: CGPoint(x: 7.0 * s, y: 3.6 * s))
      handle.addLine(to: CGPoint(x: 11.0 * s, y: 3.6 * s))
      handle.addLine(to: CGPoint(x: 11.0 * s, y: 5.2 * s))
      ctx.stroke(handle, with: .color(theme.inkMuted), style: StrokeStyle(lineWidth: 1.35 * s, lineCap: .round, lineJoin: .round))

      let bin = Path(roundedRect: CGRect(x: 4.8 * s, y: 5.4 * s, width: 8.4 * s, height: 9.4 * s), cornerRadius: 1.8 * s)
      ctx.stroke(bin, with: .color(theme.inkSecondary), style: StrokeStyle(lineWidth: 1.4 * s))
    }
    .frame(width: size, height: size)
  }
}


/// 🐾 Warm clay pet companion emblem (Pet Home tab).
public struct ClayPetHomeIcon: View {
  let theme: ThemeController
  let active: Bool
  var size: CGFloat = 16

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 20.0
      let stroke = active ? theme.clayIllustrationStroke : theme.inkMuted

      // Cute egg/companion oval + little top sprout
      let egg = Path(ellipseIn: CGRect(x: 4.5 * s, y: 5.5 * s, width: 11.0 * s, height: 12.2 * s))
      if active {
        ctx.fill(egg, with: .color(theme.clayBody.opacity(theme.isDark ? 0.34 : 0.56)))
      }
      ctx.stroke(egg, with: .color(stroke), style: StrokeStyle(lineWidth: 1.55 * s, lineCap: .round))

      // Sprout stem & leaf
      var stem = Path()
      stem.move(to: CGPoint(x: 10.0 * s, y: 5.5 * s))
      stem.addLine(to: CGPoint(x: 10.0 * s, y: 2.8 * s))
      ctx.stroke(stem, with: .color(active ? theme.clayPaw : stroke), style: StrokeStyle(lineWidth: 1.45 * s, lineCap: .round))

      let leaf = Path(ellipseIn: CGRect(x: 10.0 * s, y: 2.0 * s, width: 3.4 * s, height: 2.1 * s))
      ctx.fill(leaf, with: .color(active ? theme.clayPaw : stroke.opacity(0.75)))

      // Two cheerful eyes
      ctx.fill(Path(ellipseIn: CGRect(x: 7.4 * s, y: 9.8 * s, width: 1.6 * s, height: 1.6 * s)), with: .color(stroke))
      ctx.fill(Path(ellipseIn: CGRect(x: 11.0 * s, y: 9.8 * s, width: 1.6 * s, height: 1.6 * s)), with: .color(stroke))
    }
    .frame(width: size, height: size)
  }
}

/// 🧩 Modular capability blocks icon (Capability Center / Plugin Switchboard).
public struct ClayModulesGridIcon: View {
  let theme: ThemeController
  let active: Bool
  var size: CGFloat = 16

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 20.0
      let stroke = active ? theme.clayIllustrationStroke : theme.inkMuted
      let rects: [CGRect] = [
        CGRect(x: 3.5 * s, y: 3.5 * s, width: 5.4 * s, height: 5.4 * s),
        CGRect(x: 11.1 * s, y: 3.5 * s, width: 5.4 * s, height: 5.4 * s),
        CGRect(x: 3.5 * s, y: 11.1 * s, width: 5.4 * s, height: 5.4 * s),
      ]
      for (i, r) in rects.enumerated() {
        let p = Path(roundedRect: r, cornerRadius: 1.6 * s)
        if active && i == 0 {
          ctx.fill(p, with: .color(theme.clayBody.opacity(theme.isDark ? 0.36 : 0.56)))
        }
        ctx.stroke(p, with: .color(stroke), style: StrokeStyle(lineWidth: 1.45 * s, lineJoin: .round))
      }
      // Plus tile bottom-right representing pluggable extensions
      var plus = Path()
      plus.move(to: CGPoint(x: 13.8 * s, y: 11.6 * s))
      plus.addLine(to: CGPoint(x: 13.8 * s, y: 16.0 * s))
      plus.move(to: CGPoint(x: 11.6 * s, y: 13.8 * s))
      plus.addLine(to: CGPoint(x: 16.0 * s, y: 13.8 * s))
      ctx.stroke(plus, with: .color(active ? theme.clayPaw : stroke), style: StrokeStyle(lineWidth: 1.55 * s, lineCap: .round))
    }
    .frame(width: size, height: size)
  }
}

/// 💧 Warm clay hydration & schedule drop icon (Wellness & Timed Reminders module).
public struct ClayWaterDropIcon: View {
  let theme: ThemeController
  let active: Bool
  var size: CGFloat = 16

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 20.0
      let stroke = active ? theme.clayIllustrationStroke : theme.inkMuted
      var drop = Path()
      drop.move(to: CGPoint(x: 10.0 * s, y: 2.8 * s))
      drop.addCurve(
        to: CGPoint(x: 15.6 * s, y: 12.0 * s),
        control1: CGPoint(x: 12.6 * s, y: 6.4 * s),
        control2: CGPoint(x: 15.6 * s, y: 9.0 * s)
      )
      drop.addCurve(
        to: CGPoint(x: 10.0 * s, y: 17.4 * s),
        control1: CGPoint(x: 15.6 * s, y: 15.2 * s),
        control2: CGPoint(x: 13.2 * s, y: 17.4 * s)
      )
      drop.addCurve(
        to: CGPoint(x: 4.4 * s, y: 12.0 * s),
        control1: CGPoint(x: 6.8 * s, y: 17.4 * s),
        control2: CGPoint(x: 4.4 * s, y: 15.2 * s)
      )
      drop.addCurve(
        to: CGPoint(x: 10.0 * s, y: 2.8 * s),
        control1: CGPoint(x: 4.4 * s, y: 9.0 * s),
        control2: CGPoint(x: 7.4 * s, y: 6.4 * s)
      )
      drop.closeSubpath()

      if active {
        ctx.fill(drop, with: .color(theme.clayBody.opacity(theme.isDark ? 0.34 : 0.50)))
      }
      ctx.stroke(drop, with: .color(stroke), style: StrokeStyle(lineWidth: 1.55 * s, lineCap: .round, lineJoin: .round))

      // Subtle glossy crescent highlight
      var shine = Path()
      shine.move(to: CGPoint(x: 7.6 * s, y: 12.4 * s))
      shine.addCurve(
        to: CGPoint(x: 9.2 * s, y: 14.5 * s),
        control1: CGPoint(x: 7.6 * s, y: 13.7 * s),
        control2: CGPoint(x: 8.3 * s, y: 14.4 * s)
      )
      ctx.stroke(shine, with: .color(stroke.opacity(0.65)), style: StrokeStyle(lineWidth: 1.25 * s, lineCap: .round))
    }
    .frame(width: size, height: size)
  }
}

/// 🎮 Warm clay handheld arcade pad icon (Mini-Games module).
public struct ClayArcadeGameIcon: View {
  let theme: ThemeController
  let active: Bool
  var size: CGFloat = 16

  public var body: some View {
    Canvas { ctx, sz in
      let s = sz.width / 20.0
      let stroke = active ? theme.clayIllustrationStroke : theme.inkMuted
      let bodyRect = Path(roundedRect: CGRect(x: 2.8 * s, y: 5.4 * s, width: 14.4 * s, height: 9.6 * s), cornerRadius: 4.2 * s)
      if active {
        ctx.fill(bodyRect, with: .color(theme.clayBody.opacity(theme.isDark ? 0.34 : 0.50)))
      }
      ctx.stroke(bodyRect, with: .color(stroke), style: StrokeStyle(lineWidth: 1.55 * s, lineJoin: .round))

      // D-pad on left
      var dpad = Path()
      dpad.move(to: CGPoint(x: 6.8 * s, y: 8.3 * s))
      dpad.addLine(to: CGPoint(x: 6.8 * s, y: 12.1 * s))
      dpad.move(to: CGPoint(x: 4.9 * s, y: 10.2 * s))
      dpad.addLine(to: CGPoint(x: 8.7 * s, y: 10.2 * s))
      ctx.stroke(dpad, with: .color(stroke), style: StrokeStyle(lineWidth: 1.45 * s, lineCap: .round))

      // Two action dots on right
      ctx.fill(Path(ellipseIn: CGRect(x: 12.0 * s, y: 8.4 * s, width: 1.9 * s, height: 1.9 * s)), with: .color(active ? theme.clayPaw : stroke))
      ctx.fill(Path(ellipseIn: CGRect(x: 13.8 * s, y: 10.4 * s, width: 1.9 * s, height: 1.9 * s)), with: .color(stroke))
    }
    .frame(width: size, height: size)
  }
}

/// Unified renderer mapping `CapabilityIconKind` onto bespoke Clay vector icons.
public struct CapabilityIconView: View {
  let kind: CapabilityIconKind
  let theme: ThemeController
  let active: Bool
  var hasItems: Bool = false
  var size: CGFloat = 16

  public var body: some View {
    switch kind {
    case .chargeSpark:
      ClayChargeSparkIcon(theme: theme, active: active, size: size)
    case .frogTummy:
      ClayFrogTummyIcon(theme: theme, active: active, hasItems: hasItems, size: size + 1)
    case .waterDrop:
      ClayWaterDropIcon(theme: theme, active: active, size: size)
    case .arcadeGame:
      ClayArcadeGameIcon(theme: theme, active: active, size: size)
    case .aiChat:
      Image(systemName: "bubble.left.and.text.bubble.right.fill")
        .font(.system(size: max(11, size - 2), weight: .semibold))
        .foregroundStyle(active ? theme.accentPrimary : theme.inkSecondary)
        .frame(width: size, height: size)
    case .modulesGrid:
      ClayModulesGridIcon(theme: theme, active: active, size: size)
    case .petHome:
      ClayPetHomeIcon(theme: theme, active: active, size: size)
    }
  }
}
