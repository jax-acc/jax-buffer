import Cocoa
import Observation
import PetCore
import SwiftUI

/// Parses `#RRGGBB` / `#RRGGBBAA` hex tokens declared in `UIThemeManifest` JSON files
/// using an allocation-free UTF-8 nibble loop (zero `Scanner` / `String` heap allocations).
public enum ThemeColorParser {
  public static func nsColor(hex: String, alpha: Double = 1.0) -> NSColor {
    var value: UInt64 = 0
    var digits = 0
    for byte in hex.utf8 {
      let nibble: UInt64
      switch byte {
      case 48...57: nibble = UInt64(byte - 48)          // '0'...'9'
      case 65...70: nibble = UInt64(byte - 55)          // 'A'...'F'
      case 97...102: nibble = UInt64(byte - 87)         // 'a'...'f'
      case 35, 32, 9, 10, 13: continue                  // '#', whitespace
      default: return NSColor.white.withAlphaComponent(alpha)
      }
      value = (value << 4) | nibble
      digits += 1
    }
    guard digits == 6 || digits == 8 else {
      return NSColor.white.withAlphaComponent(alpha)
    }
    let r, g, b: CGFloat
    var a = CGFloat(alpha)
    if digits == 8 {
      r = CGFloat((value >> 24) & 0xFF) / 255.0
      g = CGFloat((value >> 16) & 0xFF) / 255.0
      b = CGFloat((value >> 8) & 0xFF) / 255.0
      a *= CGFloat(value & 0xFF) / 255.0
    } else {
      r = CGFloat((value >> 16) & 0xFF) / 255.0
      g = CGFloat((value >> 8) & 0xFF) / 255.0
      b = CGFloat(value & 0xFF) / 255.0
    }
    return NSColor(calibratedRed: r, green: g, blue: b, alpha: max(0, min(1, a)))
  }

  public static func color(hex: String, alpha: Double = 1.0) -> Color {
    Color(nsColor: nsColor(hex: hex, alpha: alpha))
  }
}

/// Pre-resolved immutable palette cached on `ThemeController` so every SwiftUI body read
/// is a zero-allocation O(1) struct field access instead of re-parsing hex strings 150+ times/pass.
private struct ResolvedThemePalette {
  let isDark: Bool
  let nsAppearance: NSAppearance?
  let windowCornerRadius: CGFloat
  let surfaceCornerRadius: CGFloat
  let windowBackground: Color
  let windowBackgroundNSColor: NSColor
  let inputSurface: Color
  let inputFocusSurface: Color
  let itemSurface: Color
  let itemHoverSurface: Color
  let controlTrackSurface: Color
  let activeWashSurface: Color
  let switchOffSurface: Color
  let borderColor: Color
  let accentPrimary: Color
  let accentSecondary: Color
  let onAccentText: Color
  let stampMuted: Color
  let destructiveWarm: Color
  let clayBody: Color
  let clayBelly: Color
  let clayPaw: Color
  let clayIllustrationStroke: Color
  let clayFaceStroke: Color
  let clayKnobFill: Color
  let switchKnobOff: Color
  let tuckHandleBar: Color
  let brandWordmarkGradient: LinearGradient
  let brandEyeBg: Color
  let brandEyeIris: Color
  let brandEyePupil: Color
  let inkPrimary: Color
  let inkSecondary: Color
  let inkMuted: Color
  let inkFaint: Color
  let successColor: Color
  let tooltipBg: Color
  let tooltipInk: Color
  let bubbleBg: Color
  let bubbleBorder: Color
  let bubbleText: Color
  let toastBg: Color
  let toastInk: Color

  init(manifest m: UIThemeManifest) {
    let dark = (m.appearanceMode == .dark)
    let accent = ThemeColorParser.color(hex: m.accentPrimaryHex)
    let winBgNS = ThemeColorParser.nsColor(hex: m.windowBackgroundHex, alpha: m.windowBackgroundAlpha)
    let winBg = Color(nsColor: winBgNS)
    self.isDark = dark
    self.nsAppearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    self.windowCornerRadius = CGFloat(m.windowCornerRadius)
    self.surfaceCornerRadius = CGFloat(m.surfaceCornerRadius)
    self.windowBackground = winBg
    self.windowBackgroundNSColor = winBgNS
    self.inputSurface = ThemeColorParser.color(hex: m.inputFillHex, alpha: m.inputFillAlpha)
    self.inputFocusSurface = ThemeColorParser.color(hex: m.inputFocusFillHex, alpha: m.inputFocusFillAlpha)
    self.itemSurface = ThemeColorParser.color(hex: m.surfaceFillHex, alpha: m.surfaceFillAlpha)
    self.itemHoverSurface = ThemeColorParser.color(hex: m.surfaceElevatedHex, alpha: m.surfaceElevatedAlpha)
    self.controlTrackSurface = ThemeColorParser.color(hex: m.controlTrackHex, alpha: m.controlTrackAlpha)
    self.activeWashSurface = ThemeColorParser.color(hex: m.activeWashHex, alpha: m.activeWashAlpha)
    self.switchOffSurface = ThemeColorParser.color(hex: m.switchOffHex, alpha: m.switchOffAlpha)
    self.borderColor = ThemeColorParser.color(hex: m.borderHex, alpha: m.borderAlpha)
    self.accentPrimary = accent
    self.accentSecondary = ThemeColorParser.color(hex: m.accentSecondaryHex)
    self.onAccentText = ThemeColorParser.color(hex: m.onAccentTextHex)
    self.stampMuted = ThemeColorParser.color(hex: m.stampMutedHex)
    self.destructiveWarm = ThemeColorParser.color(hex: m.warningHex)
    self.clayBody = ThemeColorParser.color(hex: m.clayBodyHex)
    self.clayBelly = ThemeColorParser.color(hex: m.clayBellyHex)
    self.clayPaw = ThemeColorParser.color(hex: m.clayPawHex)
    self.clayIllustrationStroke = dark ? accent : ThemeColorParser.color(hex: "#6B4C0E")
    self.clayFaceStroke = ThemeColorParser.color(hex: "#4A3C19")
    self.clayKnobFill = ThemeColorParser.color(hex: dark ? "#2B2822" : m.windowBackgroundHex)
    self.switchKnobOff = ThemeColorParser.color(hex: dark ? "#EFECE4" : "#FFFDF8")
    self.tuckHandleBar = ThemeColorParser.color(hex: m.surfaceFillHex, alpha: 0.18)
    self.brandWordmarkGradient = LinearGradient(
      colors: [
        ThemeColorParser.color(hex: m.brandWordmarkStartHex),
        ThemeColorParser.color(hex: m.brandWordmarkEndHex),
      ],
      startPoint: .topLeading,
      endPoint: .bottomTrailing
    )
    self.brandEyeBg = ThemeColorParser.color(hex: m.brandEyeBgHex)
    self.brandEyeIris = ThemeColorParser.color(hex: m.brandEyeIrisHex)
    self.brandEyePupil = ThemeColorParser.color(hex: m.brandEyePupilHex)
    self.inkPrimary = ThemeColorParser.color(hex: m.inkPrimaryHex)
    self.inkSecondary = ThemeColorParser.color(hex: m.inkSecondaryHex)
    self.inkMuted = ThemeColorParser.color(hex: m.inkMutedHex)
    self.inkFaint = ThemeColorParser.color(hex: m.inkFaintHex)
    self.successColor = ThemeColorParser.color(hex: m.successHex)
    self.tooltipBg = ThemeColorParser.color(hex: m.tooltipBackgroundHex)
    self.tooltipInk = ThemeColorParser.color(hex: m.tooltipTextHex)
    self.bubbleBg = ThemeColorParser.color(hex: m.bubbleBackgroundHex, alpha: m.bubbleBackgroundAlpha)
    self.bubbleBorder = ThemeColorParser.color(hex: m.bubbleBorderHex, alpha: m.bubbleBorderAlpha)
    self.bubbleText = ThemeColorParser.color(hex: m.bubbleTextHex)
    self.toastBg = ThemeColorParser.color(hex: dark ? "#2D2A24" : "#2A251D")
    self.toastInk = ThemeColorParser.color(hex: dark ? m.accentPrimaryHex : m.windowBackgroundHex)
  }
}

/// Reactive runtime UI theme controller bound to `PackRegistry` & `SettingsStore`.
/// Strictly implements every semantic token declared in `docs/design/ui-kit-standard.md`.
@MainActor
@Observable
public final class ThemeController {
  public private(set) var activeTheme: UIThemeManifest
  public private(set) var availableThemes: [UIThemeManifest]
  private var palette: ResolvedThemePalette

  @ObservationIgnored private let packRegistry: PackRegistry
  @ObservationIgnored private var imageCache: [String: NSImage] = [:]

  public init(packRegistry: PackRegistry, initialThemeId: String) {
    self.packRegistry = packRegistry
    self.availableThemes = Self.orderedThemes(packRegistry.availableThemes)
    let resolved = packRegistry.resolveTheme(id: initialThemeId)
    self.activeTheme = resolved
    self.palette = ResolvedThemePalette(manifest: resolved)
  }

  public func selectTheme(id: String) {
    availableThemes = Self.orderedThemes(packRegistry.availableThemes)
    let resolved = packRegistry.resolveTheme(id: id)
    if resolved != activeTheme {
      activeTheme = resolved
      palette = ResolvedThemePalette(manifest: resolved)
    }
  }

  public func refreshFromPacks(selectedThemeId: String) {
    imageCache.removeAll()
    availableThemes = Self.orderedThemes(packRegistry.availableThemes)
    let resolved = packRegistry.resolveTheme(id: selectedThemeId)
    activeTheme = resolved
    palette = ResolvedThemePalette(manifest: resolved)
  }

  public func safeImage(named name: String?) -> NSImage? {
    guard let name, !name.isEmpty else { return nil }
    if let cached = imageCache[name] { return cached }
    guard let url = packRegistry.resolveSafeVisualURL(named: name),
          let img = NSImage(contentsOf: url) else {
      return nil
    }
    imageCache[name] = img
    return img
  }

  private static func orderedThemes(_ themes: [UIThemeManifest]) -> [UIThemeManifest] {
    let rank: [String: Int] = ["morning_cream": 0, "midnight_frog": 1]
    return themes.sorted { lhs, rhs in
      let rl = rank[lhs.themeId] ?? 100
      let rr = rank[rhs.themeId] ?? 100
      if rl != rr { return rl < rr }
      return lhs.displayName < rhs.displayName
    }
  }

  // MARK: Appearance & Geometry

  public var isDark: Bool { palette.isDark }
  public var nsAppearance: NSAppearance? { palette.nsAppearance }
  public var windowCornerRadius: CGFloat { palette.windowCornerRadius }
  public var surfaceCornerRadius: CGFloat { palette.surfaceCornerRadius }

  // MARK: Surface Tokens

  public var windowBackground: Color { palette.windowBackground }
  public var windowBackgroundNSColor: NSColor { palette.windowBackgroundNSColor }
  public var inputSurface: Color { palette.inputSurface }
  public var inputFocusSurface: Color { palette.inputFocusSurface }
  public var itemSurface: Color { palette.itemSurface }
  public var itemHoverSurface: Color { palette.itemHoverSurface }
  public var controlTrackSurface: Color { palette.controlTrackSurface }
  public var activeWashSurface: Color { palette.activeWashSurface }
  public var switchOffSurface: Color { palette.switchOffSurface }
  public var surfaceFill: Color { palette.itemSurface }
  public var surfaceElevated: Color { palette.itemHoverSurface }
  public var borderColor: Color { palette.borderColor }

  // MARK: Accent, Clay & Status Tokens

  public var accentPrimary: Color { palette.accentPrimary }
  public var accentSecondary: Color { palette.accentSecondary }
  public var onAccentText: Color { palette.onAccentText }
  public var stampMuted: Color { palette.stampMuted }
  public var destructiveWarm: Color { palette.destructiveWarm }
  public var clayBody: Color { palette.clayBody }
  public var clayBelly: Color { palette.clayBelly }
  public var clayPaw: Color { palette.clayPaw }
  public var clayIllustrationStroke: Color { palette.clayIllustrationStroke }
  public var clayFaceStroke: Color { palette.clayFaceStroke }
  public var clayKnobFill: Color { palette.clayKnobFill }
  public var switchKnobOn: Color { palette.onAccentText }
  public var switchKnobOff: Color { palette.switchKnobOff }
  public var tuckHandleBar: Color { palette.tuckHandleBar }

  // MARK: Brand & Ink Tokens

  public var brandWordmarkGradient: LinearGradient { palette.brandWordmarkGradient }
  public var brandEyeBg: Color { palette.brandEyeBg }
  public var brandEyeIris: Color { palette.brandEyeIris }
  public var brandEyePupil: Color { palette.brandEyePupil }
  public var inkPrimary: Color { palette.inkPrimary }
  public var inkSecondary: Color { palette.inkSecondary }
  public var inkMuted: Color { palette.inkMuted }
  public var inkFaint: Color { palette.inkFaint }
  public var successColor: Color { palette.successColor }
  public var warningColor: Color { palette.destructiveWarm }

  // MARK: Overlay Tokens

  public var tooltipBg: Color { palette.tooltipBg }
  public var tooltipInk: Color { palette.tooltipInk }
  public var bubbleBg: Color { palette.bubbleBg }
  public var bubbleBorder: Color { palette.bubbleBorder }
  public var bubbleText: Color { palette.bubbleText }
  public var toastBg: Color { palette.toastBg }
  public var toastInk: Color { palette.toastInk }
}
