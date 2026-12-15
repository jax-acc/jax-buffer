import AppKit
import PetCore

@MainActor
enum ClaySpeechBubble {
  static func draw(_ text: String, alpha: CGFloat, bounds: CGRect, theme: UIThemeManifest, in ctx: CGContext) {
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
      .foregroundColor: ThemeColorParser.nsColor(hex: theme.bubbleTextHex),
    ]
    let str = NSAttributedString(string: text, attributes: attrs)
    let sz = str.size()
    let pw = min(bounds.width - 12, max(46, sz.width + 18))
    let ph: CGFloat = 24
    let rect = NSRect(x: bounds.midX - pw / 2, y: bounds.maxY - ph - 4, width: pw, height: ph)

    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3,
                  color: ThemeColorParser.nsColor(hex: theme.bubbleShadowHex, alpha: theme.bubbleShadowAlpha).cgColor)
    ThemeColorParser.nsColor(hex: theme.bubbleBackgroundHex, alpha: theme.bubbleBackgroundAlpha).setFill()
    NSBezierPath(roundedRect: rect, xRadius: ph / 2, yRadius: ph / 2).fill()
    ctx.restoreGState()
    ThemeColorParser.nsColor(hex: theme.bubbleBorderHex, alpha: theme.bubbleBorderAlpha).setStroke()
    let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: ph / 2, yRadius: ph / 2)
    border.lineWidth = 0.8
    border.stroke()
    str.draw(at: NSPoint(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2 + 0.5))
    ctx.restoreGState()
  }
}
